import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pricebite/core/extractors.dart';
import 'package:pricebite/core/http_client.dart';
import 'package:pricebite/core/models.dart';
import 'package:pricebite/core/pricing.dart';
import 'package:pricebite/core/state.dart';
import 'package:pricebite/models/dine_out_quote.dart';
import 'package:pricebite/models/restaurant_deal.dart';
import 'package:pricebite/models/saved_dine_out_comparison.dart';
import 'package:pricebite/screens/connected_accounts_screen.dart';
import 'package:pricebite/screens/live_compare_screen.dart';
import 'package:pricebite/services/account_storage_service.dart';
import 'package:pricebite/services/discovery/platform_discovery_service.dart';
import 'package:pricebite/services/discovery/restaurant_merger.dart';
import 'package:pricebite/services/google_maps_service.dart';
import 'package:pricebite/services/history_storage_service.dart';
import 'package:pricebite/services/platform_session_service.dart';
import 'package:pricebite/widgets/connected_status_strip.dart';
import 'package:pricebite/widgets/nearby_map_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

Restaurant _makeRest({
  required String id,
  required String name,
  String platformKey = 'district',
  double walkinPct = 0.0,
  double prebookPct = 0.0,
  double? lat = 28.5005,
  double? lng = 77.2005,
  String? phone,
  String? googlePlaceId,
  String? googleMapsUri,
  String area = 'Market Hub',
}) {
  return Restaurant(
    id: id,
    name: name,
    cuisine: 'Burgers, Fast Food',
    area: area,
    city: 'Test City',
    distanceKm: 0.6,
    lat: lat,
    lng: lng,
    hasVerifiedCoords: lat != null && lng != null,
    rating: 4.2,
    priceForTwo: 400.0,
    phone: phone,
    googlePlaceId: googlePlaceId,
    googleMapsUri: googleMapsUri,
    platformOffers: {
      platformKey: PlatformDiningOffer(
        platformKey: platformKey,
        platformName: platformKey,
        walkIn: OfferDetail(percentage: walkinPct),
        preBook: OfferDetail(percentage: prebookPct),
        payBillDeepLink: 'https://example.com/$id',
        payBillWebUrl: 'https://example.com/$id',
      ),
    },
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('RestaurantMerger Duplicate Detection & Naming', () {
    test('Merges different names sharing same Google Place ID and picks cheapest platform name', () async {
      final buzz = _makeRest(
        id: 'magicpin_1',
        name: 'Burger Buzz',
        platformKey: 'magicpin',
        walkinPct: 10.0,
      );
      final point = _makeRest(
        id: 'district_2',
        name: 'Burger Point',
        platformKey: 'district',
        walkinPct: 25.0,
        lat: 28.5006,
        lng: 77.2006,
      );

      final merged = await RestaurantMerger.mergeWithGoogleVenueCheck(
        [buzz, point],
        lookupOverride: (r) async => const GoogleVenueDetails(
          placeId: 'place_burger_point_01',
          name: 'Burger Point',
          googleMapsUri: 'https://maps.google.com/?cid=1000000001',
          lat: 28.50055,
          lng: 77.20055,
        ),
      );

      expect(merged.length, equals(1));
      expect(merged.first.name, equals('Burger Point'));
      expect(merged.first.aliases, contains('Burger Buzz'));
      expect(merged.first.platformOffers.keys, containsAll(['magicpin', 'district']));
    });

    test('Merges venues sharing normalized 10-digit phone within 500m', () {
      final a = _makeRest(
        id: 'swiggy_10',
        name: 'Burger Buzz',
        platformKey: 'swiggy',
        walkinPct: 30.0,
        phone: '+91 9000000001',
        lat: 28.5009,
        lng: 77.2008,
      );
      final b = _makeRest(
        id: 'district_20',
        name: 'Burger Point',
        platformKey: 'district',
        walkinPct: 15.0,
        phone: '090000-00001',
        lat: 28.5005,
        lng: 77.2005,
      );

      expect(RestaurantMerger.areSamePhysicalVenue(a, b), isTrue);
      final merged = RestaurantMerger.mergeLists([a], [b]);
      expect(merged.length, equals(1));
      // Swiggy has highest discount (30% vs 15%) -> cheapest platform name wins!
      expect(merged.first.name, equals('Burger Buzz'));
      expect(merged.first.aliases, contains('Burger Point'));
    });

    test('Merges punctuation, BBQ, and singular/plural variants', () {
      final chillis = _makeRest(id: 'a1', name: "Chilli's Grill");
      final chillies = _makeRest(id: 'a2', name: 'Chillies Grill', platformKey: 'swiggy');
      expect(RestaurantMerger.areSamePhysicalVenue(chillis, chillies), isTrue);

      final bbq = _makeRest(id: 'b1', name: 'BBQ Nation');
      final barbeque = _makeRest(id: 'b2', name: 'Barbeque Nation', platformKey: 'eazydiner');
      expect(RestaurantMerger.areSamePhysicalVenue(bbq, barbeque), isTrue);
    });

    test('Keeps distinct neighboring venues with different Google Place IDs separate', () {
      final buzz = _makeRest(
        id: 'district_101',
        name: 'Burger Buzz',
        lat: 28.5011,
        lng: 77.2011,
        phone: '+919000000002',
        googlePlaceId: 'place_burger_buzz_02',
      );
      final point = _makeRest(
        id: 'district_102',
        name: 'Burger Point',
        lat: 28.5005,
        lng: 77.2004,
        phone: '+919000000001',
        googlePlaceId: 'place_burger_point_01',
      );

      expect(RestaurantMerger.areSamePhysicalVenue(buzz, point), isFalse);
      expect(PlatformDiscoveryService.isStrongMatch('Burger Point', 'Burger Buzz'), isFalse);
    });

    test('Rejects merging branches > 1.2km apart even with identical names', () {
      final branchA = _makeRest(id: '1', name: 'Burger Point', lat: 28.5005, lng: 77.2005);
      final branchB = _makeRest(id: '2', name: 'Burger Point', lat: 28.6200, lng: 77.3200);
      expect(RestaurantMerger.areSamePhysicalVenue(branchA, branchB), isFalse);
    });
  });

  group('Pricing Engine Not-Eligible & Split Math', () {
    test('Applies platform discount only to eligible food portion and splits total', () {
      final page = PageOffers(
        site: Site.swiggy,
        offers: const [
          Offer(site: Site.swiggy, mode: Mode.walkin, title: '20% OFF', percent: 20, fee: 25),
        ],
        bank: const [
          BankOffer(site: Site.swiggy, title: 'HDFC 10%', percent: 10, cap: 500, minBill: 1500, matchText: 'hdfc'),
        ],
      );
      final res = quoteFor(
        page: page,
        mode: Mode.walkin,
        bill: 3000,
        notEligible: 1000,
        splitCount: 4,
        settings: Settings(cards: ['hdfc']),
        wallet: Wallet(const []),
      );
      final q = res.quote!;
      // Eligible = 2000 -> 20% = 400; After platform = 2600 -> Bank 10% = 260; Pay = 2340 + 25 = 2365
      expect(q.eligibleBill, equals(2000));
      expect(q.flatDisc, equals(400));
      expect(q.bankDisc, equals(260));
      expect(q.payNow, equals(2365));
      expect(q.perPersonPay, closeTo(591.25, 0.01));
    });
  });

  group('HTML Parser Snapshots', () {
    test('Parses Swiggy Dineout NEXT_DATA snapshot cleanly', () {
      final payload = jsonEncode({
        'props': {
          'pageProps': {
            'widgetResponse': {
              'cards': [
                {
                  'card': {
                    'card': {
                      '@type': 'type.googleapis.com/EntityInfoWithMasthead',
                      'info': {
                        'name': 'Social Cafe',
                        'locationInfo': {'lat': '28.55', 'long': '77.22'},
                      },
                    },
                  },
                },
                {
                  'card': {
                    'card': {
                      '@type': 'type.googleapis.com/DealAndOfferInfo',
                      'dayWiseOfferInfo': [
                        {
                          'tabsOfferInfo': {
                            'offersTab': [
                              {
                                'tabInfo': {'id': 'WALKIN'},
                                'tabOffers': {
                                  'offers': [
                                    {
                                      'isAvailable': true,
                                      'title': 'Flat 25% OFF',
                                      'description': 'Valid Mon-Sun',
                                      'offerCallout': [],
                                    },
                                  ],
                                },
                              },
                            ],
                          },
                          'addOnOffer': {'offers': []},
                          'dineCashInfo': {
                            'offers': [
                              {'title': '10% DineCash'},
                            ],
                          },
                        },
                      ],
                    },
                  },
                },
              ],
            },
          },
        },
      });
      final parsed = parseOffers(
        Site.swiggy,
        '<script id="__NEXT_DATA__" type="application/json">$payload</script>',
      );
      expect(parsed.name, equals('Social Cafe'));
      expect(parsed.lat, equals(28.55));
      expect(parsed.offers.first.percent, equals(25.0));
      expect(parsed.earnPercent, equals(10.0));
    });

    test('Parses EazyDiner NEXT_DATA snapshot cleanly', () {
      final payload = jsonEncode({
        'props': {
          'pageProps': {
            'detailPageV2': {
              'data': {
                'name': 'Pirate Grill',
                'location': {'latitude': 28.45, 'longitude': 77.08},
                'offers': {
                  'best_walkin': {
                    'discount': {'type': 'percentage', 'value': 30, 'maximum_discount': 1000},
                  },
                  'payment_offers': {'coupons': []},
                },
              },
            },
          },
        },
      });
      final parsed = parseOffers(
        Site.eazydiner,
        '<script id="__NEXT_DATA__">$payload</script>',
      );
      expect(parsed.name, equals('Pirate Grill'));
      expect(parsed.offers.first.percent, equals(30.0));
    });

    test('Parses District __next_f snapshot cleanly', () {
      final streamPayload = '"allOffers":[{"title":"No booking needed","offerTitle":"Flat 20% OFF","subTitle":"Anytime"}],"bankOffers":[]';
      final escaped = jsonEncode(streamPayload);
      final html = '''
        <meta property="og:title" content="Big Chill | Saket" />
        <meta name="geo.position" content="28.528;77.219" />
        <script>self.__next_f.push([1,$escaped])</script>
      ''';
      final parsed = parseOffers(Site.district, html);
      expect(parsed.name, equals('Big Chill'));
      expect(parsed.offers.first.mode, equals(Mode.walkin));
      expect(parsed.offers.first.percent, equals(20.0));
    });

    test('Parses Magicpin NEXT_DATA snapshot & extracts canonical /store/ URL', () {
      final payload = jsonEncode({
        'props': {
          'pageProps': {
            'merchantData': {
              'name': 'Biryani Blues',
              'lat': 28.41,
              'lon': 77.31,
              'magicpayPercent': 15,
            },
          },
        },
      });
      final html = '<link rel="canonical" href="https://magicpin.in/faridabad/nit/restaurant/biryani-blues/store/12345/"><script id="__NEXT_DATA__">$payload</script>';
      final parsed = parseOffers(Site.magicpin, html);
      expect(parsed.name, equals('Biryani Blues'));
      expect(parsed.offers.first.percent, equals(15.0));
      expect(
        PlatformDiscoveryService.extractMagicpinCanonicalUrl(
          html,
          'https://magicpin.in/profilemerchant?userId=12345',
          'https://magicpin.in/profilemerchant?userId=12345',
        ),
        equals('https://magicpin.in/faridabad/nit/restaurant/biryani-blues/store/12345/'),
      );
    });
  });

  group('PlatformSessionService, Storage Notifiers & Bounded LRU', () {
    test('Routes EazyDiner Pay Bill to payeazy-payment and resolves intent/UPI URIs', () {
      expect(
        PlatformSessionService.resolveWebUrl(
          platformKey: 'eazydiner',
          mode: PlatformWebMode.payBill,
          restaurantWebUrl: 'https://www.eazydiner.com/delhi-ncr/restaurants/big-chill-1234',
        ),
        equals('https://www.eazydiner.com/delhi-ncr/payeazy-payment/big-chill-1234'),
      );

      final resolvedIntent = PlatformSessionService.resolveExternalUri(
        'intent://pay?pa=merchant@okaxis&am=100#Intent;scheme=upi;package=com.google.android.apps.nbu.paisa.user;end',
      );
      expect(resolvedIntent?.scheme, equals('upi'));
      expect(resolvedIntent?.host, equals('pay'));
    });

    test('Disconnecting one platform preserves other platforms connected state', () async {
      await AccountStorageService.updateAccountLogin(
        platformKey: 'swiggy',
        isLoggedIn: true,
        membership: 'Swiggy One',
      );
      await AccountStorageService.updateAccountLogin(
        platformKey: 'eazydiner',
        isLoggedIn: true,
        credits: 450,
        membership: 'EazyDiner Prime',
      );

      await PlatformSessionService.disconnectPlatform('swiggy');
      final accs = await AccountStorageService.loadAccounts();
      expect(accs['swiggy']!.isLoggedIn, isFalse);
      expect(accs['eazydiner']!.isLoggedIn, isTrue);
      expect(accs['eazydiner']!.availableCredits, equals(450));
      expect(await PlatformSessionService.consumePendingReset('swiggy'), isTrue);
      expect(await PlatformSessionService.consumePendingReset('eazydiner'), isFalse);
    });

    test('HistoryStorageService and AccountStorageService emit change events cleanly', () async {
      var histCount = 0;
      void onHist() => histCount++;
      HistoryStorageService.changes.addListener(onHist);
      try {
        const svc = HistoryStorageService();
        await svc.saveDineOutComparison(SavedDineOutComparison(
          id: 'cmp_1',
          restaurantId: 'district_1',
          restaurantName: 'Burger Point',
          totalBill: 1200,
          notEligibleAmount: 200,
          splitCount: 2,
          createdAt: DateTime.now(),
          quotes: const [DineOutQuote(id: 'district', platformName: 'District', platformOfferPercent: 20)],
        ));
        expect(histCount, equals(1));
        final loaded = await svc.getSavedDineOutComparisons();
        expect(loaded.first.restaurantId, equals('district_1'));
        expect(loaded.first.splitCount, equals(2));
      } finally {
        HistoryStorageService.changes.removeListener(onHist);
      }

      expect(await AccountStorageService.loadUserBankCards(), isEmpty);
      await AccountStorageService.saveUserBankCards(['HDFC Swiggy Credit Card']);
      expect(await AccountStorageService.loadUserBankCards(), equals(['HDFC Swiggy Credit Card']));
    });

    test('LruMap evicts least-recently-used key when full', () {
      final cache = LruMap<String, int>(maxEntries: 2);
      cache['a'] = 1;
      cache['b'] = 2;
      // Access 'a' to promote it as most recent
      expect(cache['a'], equals(1));
      cache['c'] = 3;
      expect(cache.containsKey('b'), isFalse);
      expect(cache['a'], equals(1));
      expect(cache['c'], equals(3));
    });
  });

  group('UI Widget Smoke Checks (Connected Grid, Status Strip, Map View, Split/Alcohol Controls)', () {
    testWidgets('ConnectedAccountsScreen renders 2x2 platform login grid & privacy disclosure', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: ConnectedAccountsScreen()));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();

      expect(find.text('Official Platform Logins'), findsOneWidget);
      expect(find.text('0/4 connected'), findsOneWidget);
      expect(find.textContaining('PriceBite never sees your OTP'), findsOneWidget);
      expect(find.text('Connect'), findsNWidgets(4));
    });

    testWidgets('ConnectedStatusStrip updates reactively on login/disconnect', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConnectedStatusStrip(onTap: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('0/4 platforms connected'), findsOneWidget);

      await AccountStorageService.updateAccountLogin(platformKey: 'eazydiner', isLoggedIn: true);
      await tester.pumpAndSettle();
      expect(find.text('1/4 platforms connected'), findsOneWidget);
    });

    testWidgets('NearbyMapView renders pinned restaurants and selection card', (tester) async {
      final venues = [
        _makeRest(id: 'district_1', name: 'Burger Point', walkinPct: 25, lat: 28.5006, lng: 77.2006),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NearbyMapView(
              restaurants: venues,
              userLat: 28.5000,
              userLng: 77.2000,
              onOpenRestaurant: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Burger Point'), findsOneWidget);
      expect(find.text('Compare'), findsOneWidget);
    });

    testWidgets('LiveCompareScreen exposes Split & Alcohol controls and My Cards preview', (tester) async {
      final rest = _makeRest(id: 'district_1', name: 'Burger Point', walkinPct: 20);
      await tester.pumpWidget(
        MaterialApp(
          home: LiveCompareScreen(
            restaurantId: 'district_1',
            restaurantName: 'Burger Point',
            restaurantArea: 'Market Hub',
            restaurantCity: 'Test City',
            restaurantLat: 28.5006,
            restaurantLng: 77.2006,
            restaurant: rest,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('My Cards'), findsOneWidget);
      expect(find.text('Split'), findsOneWidget);
      await tester.tap(find.text('Split'));
      await tester.pump();
      expect(find.text('Alcohol / Excluded ₹'), findsOneWidget);
      expect(find.text('÷1'), findsOneWidget);
    });
  });
}
