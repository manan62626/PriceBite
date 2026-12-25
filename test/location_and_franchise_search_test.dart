import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pricebite/services/nearby_service.dart';
import 'package:pricebite/services/offer_service.dart';
import 'package:pricebite/services/restaurant_cache_service.dart';

void main() {
  setUp(() {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
  });

  group('Custom location persistence & query parsing', () {
    test('RestaurantCacheService saves, loads, tracks recent, and clears desired location', () async {
      expect(await RestaurantCacheService.loadSelectedLocation(), isNull);

      await RestaurantCacheService.saveSelectedLocation(
        displayName: 'Indiranagar, Bengaluru',
        lat: 12.9784,
        lng: 77.6408,
      );

      final loaded = await RestaurantCacheService.loadSelectedLocation();
      expect(loaded, isNotNull);
      expect(loaded!.displayName, 'Indiranagar, Bengaluru');
      expect(loaded.lat, closeTo(12.9784, 0.0001));
      expect(loaded.lng, closeTo(77.6408, 0.0001));

      final recents = await RestaurantCacheService.loadRecentLocations();
      expect(recents, isNotEmpty);
      expect(recents.first.displayName, 'Indiranagar, Bengaluru');

      await RestaurantCacheService.clearSelectedLocation();
      expect(await RestaurantCacheService.loadSelectedLocation(), isNull);
    });

    test('parseQueryWithLocation splits city/area hints without corrupting restaurant names', () async {
      final anardanaDelhi = await NearbyService.parseQueryWithLocation('anardana delhi');
      expect(anardanaDelhi.restaurantQuery.toLowerCase(), 'anardana');
      expect(anardanaDelhi.locationHint, 'delhi');
      expect(anardanaDelhi.targetLat, isNotNull);
      expect(anardanaDelhi.targetLat!, inInclusiveRange(28.5, 28.8));

      final prepSplit = await NearbyService.parseQueryWithLocation('Anardana in South Delhi');
      expect(prepSplit.restaurantQuery, 'Anardana');
      expect(prepSplit.locationHint, 'south delhi');

      final toitBlr = await NearbyService.parseQueryWithLocation('Toit Indiranagar');
      expect(toitBlr.restaurantQuery, 'Toit');
      expect(toitBlr.locationHint, 'indiranagar');

      final cafeDelhiHeights = await NearbyService.parseQueryWithLocation('Cafe Delhi Heights');
      expect(cafeDelhiHeights.restaurantQuery, 'Cafe Delhi Heights');
      expect(cafeDelhiHeights.locationHint, isNull);
    });

    test('matchesLocationHint accepts Delhi branches and rejects NCR satellite cities', () {
      expect(
        NearbyService.matchesLocationHint(
          locationHint: 'delhi',
          area: 'R K Puram, South Delhi',
          urlSlug: 'delhi-ncr/anardana-r-k-puram-south-delhi-682742',
          lat: 28.5726,
          lng: 77.1734,
        ),
        isTrue,
      );
      expect(
        NearbyService.matchesLocationHint(
          locationHint: 'delhi',
          area: 'Pacific Mall, NIT Faridabad',
          urlSlug: 'delhi-ncr/anardana-pacific-mall-nit-faridabad-704037',
          lat: 28.3872,
          lng: 77.3119,
        ),
        isFalse,
      );
      expect(
        NearbyService.matchesLocationHint(
          locationHint: 'delhi',
          area: 'Pacific Mall Faridabad',
          urlSlug: '/ncr/anardana-1-sector-20-faridabad',
          lat: 28.3874,
          lng: 77.3121,
        ),
        isFalse,
      );
    });
  });

  group(
    'Live location autocomplete & "anardana delhi" franchise search',
    skip: !const bool.fromEnvironment('RUN_LIVE_API_TESTS') ||
            const bool.fromEnvironment('SKIP_LIVE_API_TESTS')
        ? 'Live network test opt-in (pass --dart-define=RUN_LIVE_API_TESTS=true)'
        : false,
    () {
    test('searchLocations finds Indiranagar Bengaluru and fetches Bangalore restaurants there', () async {
      final hits = await NearbyService.searchLocations('Hauz Khas Delhi');
      expect(hits, isNotEmpty);
      expect(hits.first.lat, inInclusiveRange(28.4, 28.8));
      expect(hits.first.lng, inInclusiveRange(77.0, 77.4));

      // Selecting Indiranagar manually should return Bangalore restaurants, not Faridabad
      final blrVenues = await NearbyService.fetchNearbyRestaurants(lat: 12.9784, lng: 77.6408);
      expect(blrVenues, isNotEmpty);
      expect(
        blrVenues.any((r) => '${r.area} ${r.city}'.toLowerCase().contains('faridabad')),
        isFalse,
      );
    });

    test('Searching "anardana delhi" from Faridabad returns Delhi Anardana cards and links Delhi franchises', () async {
      const faridabadLat = 28.468;
      const faridabadLng = 77.298;

      final results = await NearbyService.searchRestaurants(
        'anardana delhi',
        userLat: faridabadLat,
        userLng: faridabadLng,
      );
      expect(results, isNotEmpty);

      final anardanaCards = results
          .where((r) => r.name.toLowerCase().contains('anardana'))
          .toList();
      expect(anardanaCards, isNotEmpty);

      final offerService = OfferService();
      for (final card in anardanaCards) {
        final locText = '${card.area} ${card.city}'.toLowerCase();
        expect(locText.contains('faridabad'), isFalse,
            reason: 'Expected Delhi franchise only, found Faridabad card: ${card.area}');
        expect(locText.contains('gurgaon'), isFalse);

        final links = await offerService.loadLinks(card.id);
        expect(links, isNotEmpty);
        for (final link in links) {
          expect(link.fetchUrl.toLowerCase().contains('faridabad'), isFalse,
              reason: 'Link on ${card.area} pointed to Faridabad: ${link.fetchUrl}');
        }
      }

      // Direct OfferService discovery with "anardana delhi" from Faridabad coordinates
      // must still lock onto Delhi franchises rather than nearby Faridabad outlets.
      final distDisc = await offerService.autoDiscoverDistrict(
        'anardana delhi',
        lat: faridabadLat,
        lng: faridabadLng,
      );
      expect(distDisc, isNotNull);
      expect(distDisc!.link.fetchUrl.toLowerCase(), contains('delhi'));
      expect(distDisc.link.fetchUrl.toLowerCase().contains('faridabad'), isFalse);

      final eazyDisc = await offerService.autoDiscoverEazyDiner(
        'anardana delhi',
        lat: faridabadLat,
        lng: faridabadLng,
      );
      expect(eazyDisc, isNotNull);
      expect(eazyDisc!.link.fetchUrl.toLowerCase(), contains('delhi'));
      expect(eazyDisc.link.fetchUrl.toLowerCase().contains('faridabad'), isFalse);
    });
  });
}
