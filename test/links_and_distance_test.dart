import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pricebite/core/linking.dart';
import 'package:pricebite/core/models.dart';
import 'package:pricebite/models/restaurant_deal.dart';
import 'package:pricebite/services/google_maps_service.dart';
import 'package:pricebite/services/nearby_service.dart';
import 'package:pricebite/services/offer_service.dart';

void main() {
  setUp(() {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
  });

  group('Links & GoogleMapsService unit checks', () {
    test('parseLink handles canonical Swiggy, District edition://, EazyDiner, Magicpin', () {
      final swiggy = parseLink(
        'https://www.swiggy.com/restaurants/cafe-delhi-heights-sector-79-faridabad-1178433/dineout',
      );
      expect(swiggy, isNotNull);
      expect(swiggy!.site, Site.swiggy);
      expect(swiggy.id, '1178433');
      expect(
        swiggy.fetchUrl,
        'https://www.swiggy.com/restaurants/cafe-delhi-heights-sector-79-faridabad-1178433/dineout',
      );

      final edition = parseLink('edition://r/198432');
      expect(edition, isNotNull);
      expect(edition!.site, Site.district);
      expect(edition.id, '198432');

      final districtListing = parseLink('https://www.district.in/dining/delhi-ncr-restaurants');
      expect(districtListing, isNull);

      final districtVenue = parseLink(
        'https://www.district.in/dining/ncr/cafe-delhi-heights-sector-79',
      );
      expect(districtVenue, isNotNull);
      expect(districtVenue!.site, Site.district);

      final magicpin = parseLink('magicpin://profilemerchant?userId=123456');
      expect(magicpin, isNotNull);
      expect(magicpin!.site, Site.magicpin);
      expect(magicpin.id, '123456');
      expect(magicpin.fetchUrl, 'https://magicpin.in/profilemerchant?userId=123456');

      final eazy = parseLink(
        'https://www.eazydiner.com/delhi-ncr/cafe-delhi-heights-sector-79-faridabad-691234',
      );
      expect(eazy, isNotNull);
      expect(eazy!.site, Site.eazydiner);
      expect(eazy.id, '691234');
    });

    test('GoogleMapsService resolves stored or build-time key and enriches safely', () async {
      await GoogleMapsService.saveApiKey('test-maps-key-only');
      expect(await GoogleMapsService.getApiKey(), 'test-maps-key-only');
      await GoogleMapsService.saveApiKey('');
      expect(await GoogleMapsService.findVenueDetails(restaurantName: ''), isNull);

      const sample = [
        Restaurant(
          id: 'r1',
          name: 'Sample Kitchen',
          cuisine: 'Indian',
          area: 'Sector 21',
          city: 'Faridabad',
          distanceKm: 1.4,
          lat: 28.47,
          lng: 77.30,
          hasVerifiedCoords: true,
          rating: 4.3,
          reviewsCount: 100,
          priceForTwo: 1200,
          platformOffers: {},
        ),
      ];
      final out = await GoogleMapsService.enrichRoadDistances(sample, 28.468, 77.298);
      expect(out.length, 1);
      expect(out.first.distanceKm, greaterThan(0));
    });
  });

  group(
    'Live API link validity & coordinate distances',
    skip: const bool.fromEnvironment('SKIP_LIVE_API_TESTS')
        ? 'Skipped live network probe when SKIP_LIVE_API_TESTS=true'
        : false,
    () {
    test('verifySwiggyLink rejects Food-Delivery-only IDs and accepts real Dineout venues', () async {
      final offerService = OfferService();

      final broken1 = await offerService.verifySwiggyLink(
        const PlatformLink(
          Site.swiggy,
          'https://www.swiggy.com/restaurants/857579/dineout',
          '857579',
        ),
      );
      final broken2 = await offerService.verifySwiggyLink(
        const PlatformLink(
          Site.swiggy,
          'https://www.swiggy.com/restaurants/28805/dineout',
          '28805',
        ),
      );
      expect(broken1, isNull, reason: 'ID 857579 is Food-Delivery only (errorCode 404 on Dineout)');
      expect(broken2, isNull, reason: 'ID 28805 is Food-Delivery only (errorCode 404 on Dineout)');

      final discovered = await offerService.autoDiscoverSwiggy(
        'Barbeque Nation',
        lat: 12.9716,
        lng: 77.5946,
      );
      expect(discovered, isNotNull);
      expect(discovered!.link.fetchUrl, contains('/dineout'));
      final verified = await offerService.verifySwiggyLink(discovered.link);
      expect(verified, isNotNull);
      expect(verified!.fetchUrl, contains('/dineout'));
    });

    test('District search API returns active dining venues with seo_url & coords', () async {
      final items = await OfferService.searchDistrictDining(
        keyword: 'cafe',
        lat: 12.9716,
        lng: 77.5946,
      );
      expect(items, isNotEmpty);
      final firstMeta = items.first['metadata'] as Map<String, dynamic>?;
      expect(firstMeta, isNotNull);
      expect((firstMeta!['seo_url'] ?? '').toString(), isNotEmpty);

      final discovered = await OfferService().autoDiscoverDistrict(
        'Toit',
        lat: 12.9716,
        lng: 77.5946,
      );
      expect(discovered, isNotNull);
      expect(discovered!.link.fetchUrl, startsWith('https://www.district.in/dining/'));
    });

    test('NearbyService verifies distances from GPS coords and blocks city-center leaks', () async {
      const faridabadLat = 28.468;
      const faridabadLng = 77.298;
      final list = await NearbyService.fetchNearbyRestaurants(
        lat: faridabadLat,
        lng: faridabadLng,
      );
      expect(list, isNotEmpty);

      int verifiedCount = 0;
      for (final r in list) {
        if (r.hasVerifiedCoords && r.lat != null && r.lng != null) {
          verifiedCount++;
          final expectedKm = OfferService.haversineKm(faridabadLat, faridabadLng, r.lat!, r.lng!);
          expect(
            (r.distanceKm - expectedKm).abs(),
            lessThanOrEqualTo(0.5),
            reason: 'Verified restaurant "${r.name}" (${r.area}) reported ${r.distanceKm} km vs GPS ${expectedKm.toStringAsFixed(2)} km',
          );
        }
        if (r.area.toLowerCase().contains('connaught place')) {
          expect(
            r.distanceKm,
            greaterThan(15.0),
            reason: 'Connaught Place venue "${r.name}" must never look nearby from Faridabad',
          );
        }
      }
      expect(verifiedCount, greaterThan(0));
    });
  });
}
