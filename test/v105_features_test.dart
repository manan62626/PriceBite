import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pricebite/core/extractors.dart';
import 'package:pricebite/core/fee_config.dart';
import 'package:pricebite/core/fetcher.dart';
import 'package:pricebite/core/http_client.dart';
import 'package:pricebite/core/linking.dart';
import 'package:pricebite/core/models.dart';
import 'package:pricebite/core/pricing.dart';
import 'package:pricebite/core/state.dart';
import 'package:pricebite/data/restaurant_repository.dart';
import 'package:pricebite/models/connected_accounts.dart';
import 'package:pricebite/models/dine_out_quote.dart';
import 'package:pricebite/models/restaurant_deal.dart';
import 'package:pricebite/models/saved_dine_out_comparison.dart';
import 'package:pricebite/screens/connected_accounts_screen.dart';
import 'package:pricebite/screens/dine_out_history_screen.dart';
import 'package:pricebite/screens/live_compare_screen.dart';
import 'package:pricebite/screens/platform_webview_screen.dart';
import 'package:pricebite/screens/saved_restaurants_screen.dart';
import 'package:pricebite/services/account_storage_service.dart';
import 'package:pricebite/services/app_update_service.dart';
import 'package:pricebite/services/discovery/fallback_offers.dart';
import 'package:pricebite/services/discovery/location_resolver.dart';
import 'package:pricebite/services/discovery/platform_discovery_service.dart';
import 'package:pricebite/services/discovery/restaurant_merger.dart';
import 'package:pricebite/services/google_maps_service.dart';
import 'package:pricebite/services/history_storage_service.dart';
import 'package:pricebite/services/offer_service.dart';
import 'package:pricebite/services/platform_session_service.dart';
import 'package:pricebite/services/restaurant_cache_service.dart';
import 'package:pricebite/services/saved_restaurants_service.dart';
import 'package:pricebite/widgets/background_webview_runner.dart';
import 'package:pricebite/widgets/compare_bill_controls.dart';
import 'package:pricebite/widgets/connected_status_strip.dart';
import 'package:pricebite/widgets/nearby_map_view.dart';
import 'package:pricebite/widgets/restaurant_deal_helpers.dart';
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

      // Distinct outlets inside the same shopping mall (same centroid <= 20m) stay separate
      final uch = _makeRest(id: 'uch_1', name: 'United Coffee House Rewind', lat: 28.4089, lng: 77.3178);
      final sagar = _makeRest(id: 'sr_1', name: 'Sagar Ratna', lat: 28.40892, lng: 77.31781, platformKey: 'swiggy');
      expect(RestaurantMerger.areSamePhysicalVenue(uch, sagar), isFalse);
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
    test('Routes EazyDiner Pay Bill to payeazy-payment and resolves intent/UPI/app URIs', () {
      expect(
        PlatformSessionService.resolveWebUrl(
          platformKey: 'eazydiner',
          mode: PlatformWebMode.payBill,
          restaurantWebUrl: 'https://www.eazydiner.com/delhi-ncr/restaurants/big-chill-1234',
        ),
        equals('https://www.eazydiner.com/payeazy-payment/delhi-ncr/big-chill-1234'),
      );
      expect(
        PlatformSessionService.resolveWebUrl(
          platformKey: 'eazydiner',
          mode: PlatformWebMode.payBill,
          restaurantWebUrl: 'https://www.eazydiner.com/hyderabad/the-dining-room-park-hyatt-649007',
        ),
        equals('https://www.eazydiner.com/payeazy-payment/hyderabad/the-dining-room-park-hyatt-649007'),
      );

      final resolvedIntent = PlatformSessionService.resolveExternalUri(
        'intent://pay?pa=merchant@okaxis&am=100#Intent;scheme=upi;package=com.google.android.apps.nbu.paisa.user;end',
      );
      expect(resolvedIntent?.scheme, equals('upi'));
      expect(resolvedIntent?.host, equals('pay'));

      // Magicpin "Pay through app" intermediate /app, /app/, & walletRecharge links route directly
      // to MagicpayActivity (`magicpin://paydeal?merchantUserId=...`) so app never drops to Home.
      final mpAppRaw = PlatformSessionService.resolveUserTriggeredAppUrl(
        Uri.parse('https://magicpin.in/app?action=walletRecharge&merchantId=1544560&utm_source=store'),
      );
      expect(mpAppRaw, equals('magicpin://paydeal?merchantUserId=1544560'));

      final mpTrailingSlashRaw = PlatformSessionService.resolveUserTriggeredAppUrl(
        Uri.parse('https://magicpin.in/app/?action=walletRecharge&merchantId=45027462&utm_campaign=buy_on_app'),
      );
      expect(mpTrailingSlashRaw, equals('magicpin://paydeal?merchantUserId=45027462'));

      final mpSchemeRaw = PlatformSessionService.resolveUserTriggeredAppUrl(
        Uri.parse('magicpin://walletRecharge?merchantId=45027462'),
      );
      expect(mpSchemeRaw, equals('magicpin://paydeal?merchantUserId=45027462'));

      // Magicpin Book & Save links drop to Home if sent to `magicpin://booking?...`; route to
      // `magicpin://profilemerchant?userId=...` so VoucherActivity opens directly on `[Book & Save]`.
      final mpBookAppRaw = PlatformSessionService.resolveUserTriggeredAppUrl(
        Uri.parse('https://magicpin.in/app?action=booking&merchantUserId=5041912'),
      );
      expect(mpBookAppRaw, equals('magicpin://profilemerchant?userId=5041912'));

      final mpBookSchemeRaw = PlatformSessionService.resolveUserTriggeredAppUrl(
        Uri.parse('magicpin://booking?merchantUserId=5041912'),
      );
      expect(mpBookSchemeRaw, equals('magicpin://profilemerchant?userId=5041912'));

      final prefillJs = PlatformSessionService.buildBillPrefillScript('magicpin', 1500);
      expect(prefillJs, contains('1500'));
      expect(prefillJs, contains('enter-amount'));
      expect(prefillJs, contains('var allowAutoClick = true;'));

      final backNavPrefillJs = PlatformSessionService.buildBillPrefillScript(
        'swiggy',
        1500,
        allowAutoClick: false,
      );
      expect(backNavPrefillJs, contains('var allowAutoClick = false;'));
      final mpAppUri = PlatformSessionService.resolveUserTriggeredAppUri(
        Uri.parse('https://magicpin.in/app?action=walletRecharge&merchantId=1544560&utm_source=store'),
      );
      expect(mpAppUri?.scheme, equals('magicpin'));
      expect(mpAppUri?.host, equals('paydeal'));
      expect(mpAppUri?.queryParameters['merchantUserId'], equals('1544560'));

      // Play Store fallback stays blocked even for explicit checkout handoffs
      expect(
        PlatformSessionService.resolveUserTriggeredAppUri(
          Uri.parse('https://play.google.com/store/apps/details?id=com.magicpin.local'),
        ),
        isNull,
      );
    });

    test('quoteFor avoids blind credit deduction unless venue explicitly allows credits', () {
      final page = PageOffers(
        site: Site.eazydiner,
        name: 'The Dining Room',
        offers: const [
          Offer(site: Site.eazydiner, mode: Mode.walkin, title: 'Flat 15% Off', percent: 15, fee: 15),
        ],
        bank: const [],
      );
      final wallet = Wallet([
        CreditLot(id: 'ez_pts', site: Site.eazydiner, amount: 150),
      ]);
      final settings = Settings(cards: const [], redeemPct: {Site.eazydiner: 100});

      final noCredQuote = quoteFor(
        page: page,
        mode: Mode.walkin,
        bill: 1500,
        settings: settings,
        wallet: wallet,
      ).quote!;
      expect(noCredQuote.credit, equals(0.0));
      expect(noCredQuote.payNow, equals(1290.0));

      final withCapQuote = quoteFor(
        page: page,
        mode: Mode.walkin,
        bill: 1500,
        settings: settings,
        wallet: wallet,
        creditsApplicable: true,
        maxRedeemPercent: 7,
      ).quote!;
      expect(withCapQuote.credit, closeTo(89.25, 0.01));
    });

    test('parseVenueInspectionResult decodes credit applicability, cashback, and exact offer', () {
      final state = PlatformSessionService.parseVenueInspectionResult(
        'magicpin',
        '{"loaded":true,"hasPayBill":true,"hasBookSeat":true,"isUnavailable":false,'
        '"walkinPercent":15,"bookingPercent":35,"convenienceFee":0,'
        '"cashbackPercent":10,"creditsAllowed":true,"maxCreditPercent":7,"maxRedeemableCredits":null,'
        '"bankOfferTexts":[]}',
      );
      expect(state, isNotNull);
      expect(state!.walkinPercent, equals(15.0));
      expect(state.bookingPercent, equals(35.0));
      expect(state.convenienceFee, equals(0.0));
      expect(state.cashbackPercent, equals(10.0));
      expect(state.creditsAllowed, isTrue);
      expect(state.maxCreditPercent, equals(7.0));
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

  group('UI Widget Smoke Checks (Connected Cards, Status Strip, Map View, Cancellable Split Controls)', () {
    testWidgets('ConnectedAccountsScreen renders unified platform cards & privacy disclosure without Sync button', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: ConnectedAccountsScreen()));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();

      expect(find.text('Platform Logins & Balances'), findsOneWidget);
      expect(find.text('0/4 connected'), findsOneWidget);
      expect(find.textContaining('auto-sync credits & memberships on app launch'), findsOneWidget);
      expect(find.text('Connect'), findsNWidgets(4));
      expect(find.text('Total Available Dining Credits'), findsNothing);
      expect(find.text('Sync'), findsNothing);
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
        _makeRest(id: 'swiggy_2', name: 'Taco Club', walkinPct: 15, lat: 28.50065, lng: 77.20065),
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
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Burger Point'), findsWidgets);
      expect(find.text('Compare'), findsWidgets);

      // Verify rapid zoom-in / zoom-out / satellite toggle never throws or overflows
      final zoomInFinder = find.byTooltip('Zoom in');
      for (var i = 0; i < 8; i++) {
        await tester.tap(zoomInFinder);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.tap(find.byTooltip('Switch to Satellite'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byTooltip('Zoom out'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
    });

    testWidgets('LiveCompareScreen removes Split and Alcohol/Drinks controls cleanly', (tester) async {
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
      expect(find.text('Payment Method'), findsOneWidget);
      expect(find.text('My Cards'), findsOneWidget);
      expect(find.text('UPI'), findsOneWidget);
      expect(find.text('Wallet'), findsOneWidget);
      expect(find.text('All Cards'), findsNothing);
      expect(find.text('HDFC'), findsNothing);
      expect(find.text('Split'), findsNothing);
      expect(find.text('Share Split'), findsNothing);
      expect(find.text('+ Drinks / Non-eligible'), findsNothing);
      expect(find.text('Alcohol / Excluded ₹'), findsNothing);

      // Switch to Pre-book and confirm date + meal slot buttons appear without All Slots
      await tester.tap(find.text('📅 Pre-book'));
      await tester.pump();
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Tomorrow'), findsOneWidget);
      expect(find.text('Date'), findsOneWidget);
      expect(find.text('Breakfast'), findsOneWidget);
      expect(find.text('Lunch'), findsOneWidget);
      expect(find.text('Dinner'), findsOneWidget);
      expect(find.text('All Slots'), findsNothing);
      expect(find.text('+ Drinks / Non-eligible'), findsNothing);
      expect(find.text('Split'), findsNothing);
    });

    test('Merges Barbecue/Barbeque spelling variants within close proximity (Themis Panipat)', () {
      final district = _makeRest(
        id: 'district_t1',
        name: 'Themis Barbeque House',
        platformKey: 'district',
        walkinPct: 15.0,
        lat: 29.3855,
        lng: 76.9719,
        area: 'GT Road',
      );
      final eazy = _makeRest(
        id: 'eazydiner_t2',
        name: 'Themis Barbecue House',
        platformKey: 'eazydiner',
        walkinPct: 25.0,
        lat: 29.3851617,
        lng: 76.9716495,
        area: 'Panipat',
      );
      final merged = RestaurantMerger.mergeLists([district], [eazy]);
      expect(merged, hasLength(1));
      expect(merged.first.platformOffers.keys, containsAll(['district', 'eazydiner']));
    });

    test('LocationResolver resolves Sector 126 Noida and preserves web Pay Bill across all 4 platforms', () async {
      final hits = await LocationResolver.searchLocations('Sector 126 Noida');
      expect(hits, isNotEmpty);
      expect(hits.first.title.toLowerCase(), contains('sector 126'));

      for (final key in ['district', 'swiggy', 'eazydiner', 'magicpin']) {
        expect(PlatformSessionService.configFor(key)?.supportsWebPayBill, isTrue);
      }

      final dirOnly = PlatformSessionService.parseVenueInspectionResult('district', jsonEncode({
        'loaded': true,
        'hasPayBill': false,
        'hasBookSeat': false,
        'isUnavailable': true,
        'unavailableReason': 'No Pay Bill or Table Booking active right now',
      }));
      expect(dirOnly?.isUnavailable, isTrue);
      expect(dirOnly?.hasPayBill, isFalse);

      final liveVenue = PlatformSessionService.parseVenueInspectionResult('swiggy', jsonEncode({
        'loaded': true,
        'hasPayBill': true,
        'hasBookSeat': true,
        'isUnavailable': false,
        'walkinPercent': 30,
        'convenienceFee': 25,
        'bankOfferTexts': ['HDFC Credit Card 10% off up to ₹500 on min bill ₹1500'],
      }));
      expect(liveVenue?.hasPayBill, isTrue);
      expect(liveVenue?.walkinPercent, 30.0);
      expect(liveVenue?.convenienceFee, 25.0);
    });

    test('Magicpin MagicPay does not double-deduct wallet magicPoints or invent 500 cap', () {
      final inspectJs = PlatformSessionService.buildVenueInspectionScript('magicpin');
      expect(inspectJs, contains('maxMagicpointsUsable'));
      expect(inspectJs, contains('creditsAllowed = false'));

      final page = buildFallbackOffersForSite(
        Site.magicpin,
        name: 'Bake It Pure',
        customWalkinPercent: 40,
      );
      final wallet = Wallet([
        CreditLot(id: 'mp_pts', site: Site.magicpin, amount: 516),
      ]);
      final settings = Settings(cards: const [], redeemPct: {Site.magicpin: 100});
      final q = quoteFor(
        page: page,
        mode: Mode.walkin,
        bill: 1500,
        settings: settings,
        wallet: wallet,
        creditsApplicable: false,
      ).quote!;
      expect(q.flatDisc, equals(600.0));
      expect(q.credit, equals(0.0));
      expect(q.payNow, equals(905.0));

      final swPre = PlatformSessionService.buildBillPrefillScript('swiggy', 1500);
      expect(swPre, contains('swiggy'));
      expect(swPre, contains('1500'));

      expect(
        PlatformDiscoveryService.sanitizeSwiggyUrl('https://www.swiggy.com/dineout', '991122'),
        equals('https://www.swiggy.com/restaurants/991122/dineout'),
      );
      expect(
        PlatformDiscoveryService.sanitizeSwiggyUrl(
          'https://www.swiggy.com/restaurants/cafe-delhi-heights-991122/dineout',
          '991122',
        ),
        equals('https://www.swiggy.com/restaurants/cafe-delhi-heights-991122/dineout'),
      );
    });

    test('Strictly separates Walk-in and Pre-book offers across all 4 platforms', () {
      // 1. Swiggy Dineout: WALK-IN (15%) stays separate from PREBOOK (40% One / 20% regular)
      final swPayload = jsonEncode({
        'props': {
          'pageProps': {
            'widgetResponse': {
              'cards': [
                {
                  'card': {
                    'card': {
                      '@type': 'type.googleapis.com/DealAndOfferInfo',
                      'dayWiseOfferInfo': [
                        {
                          'tabsOfferInfo': {
                            'offersTab': [
                              {
                                'tabInfo': {'id': 'PREBOOK', 'title': 'Pre-booking offers'},
                                'tabOffers': {
                                  'offers': [
                                    {
                                      'isAvailable': true,
                                      'title': 'Flat 40% off on Total Bill',
                                      'description': 'Available on Mon-Sun with booking fee: ₹25',
                                      'offerCallout': [
                                        {'logo': 'dineout/OneExclusive.png'},
                                      ],
                                    },
                                    {
                                      'isAvailable': true,
                                      'title': 'Flat 20% off on total bill',
                                      'description': 'Available on Mon-Sun',
                                      'offerCallout': [],
                                    },
                                  ],
                                },
                              },
                              {
                                'tabInfo': {'id': 'WALK-IN', 'title': 'Walk-in offers'},
                                'tabOffers': {
                                  'offers': [
                                    {
                                      'isAvailable': true,
                                      'title': 'Flat 15% off on total bill',
                                      'description': 'Pay bill via Swiggy to get offer',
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
                              {'title': '10% cashback'},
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
      final swPage = parseOffers(
        Site.swiggy,
        '<script id="__NEXT_DATA__" type="application/json">$swPayload</script>',
      );
      final noOneSettings = Settings(cards: const []);
      final emptyWallet = Wallet(const []);
      final swWalkin = quoteFor(page: swPage, mode: Mode.walkin, bill: 1500, settings: noOneSettings, wallet: emptyWallet).quote!;
      final swBooking = quoteFor(page: swPage, mode: Mode.booking, bill: 1500, settings: noOneSettings, wallet: emptyWallet).quote!;
      expect(swWalkin.offer.percent, equals(15.0));
      expect(swBooking.offer.percent, equals(20.0));

      // 2. District: Pre-book slot only (20%) + payNow must NOT leak 20% into Walk-in
      final distPayload = jsonEncode(
        '"allOffers":[{"title":"From 6:00 PM, today","subTitle":"29 slots left","offerTitle":"FLAT 20% OFF"}],'
        '"bankOffers":[],"payNow":{"title":"Pay bill"}',
      );
      final distPage = parseOffers(
        Site.district,
        '<meta property="og:title" content="Cafe Delhi Heights | Faridabad" />'
        '<script>self.__next_f.push([1,$distPayload])</script>',
      );
      final distWalkin = quoteFor(page: distPage, mode: Mode.walkin, bill: 1500, settings: noOneSettings, wallet: emptyWallet).quote!;
      final distBooking = quoteFor(page: distPage, mode: Mode.booking, bill: 1500, settings: noOneSettings, wallet: emptyWallet).quote!;
      expect(distWalkin.offer.percent, equals(0.0));
      expect(distBooking.offer.percent, equals(20.0));

      // 3. EazyDiner: best_walkin=null & best_deals=15 must NOT leak 15% into Walk-in
      final ezPayload = jsonEncode({
        'props': {
          'pageProps': {
            'detailPageV2': {
              'data': {
                'name': 'Cafe Delhi Heights',
                'accepts_eazypay': true,
                'offers': {
                  'best_walkin': null,
                  'best_deals': {
                    'discount': {'type': 'percentage', 'value': 15},
                  },
                  'payment_offers': {'coupons': []},
                },
              },
            },
          },
        },
      });
      final ezPage = parseOffers(Site.eazydiner, '<script id="__NEXT_DATA__">$ezPayload</script>');
      final ezWalkin = quoteFor(page: ezPage, mode: Mode.walkin, bill: 1500, settings: noOneSettings, wallet: emptyWallet).quote!;
      final ezBooking = quoteFor(page: ezPage, mode: Mode.booking, bill: 1500, settings: noOneSettings, wallet: emptyWallet).quote!;
      expect(ezWalkin.offer.percent, equals(0.0));
      expect(ezBooking.offer.percent, equals(15.0));

      // 4. Fallback builder must NEVER copy booking/walkin/30% Swiggy One across modes
      final fbDist = buildFallbackOffersForSite(Site.district, customBookingPercent: 25);
      expect(fbDist.offers.where((o) => o.mode == Mode.walkin), isEmpty);
      expect(fbDist.offers.where((o) => o.mode == Mode.booking).single.percent, equals(25.0));

      final fbSw = buildFallbackOffersForSite(Site.swiggy, customWalkinPercent: 15);
      expect(fbSw.offers.where((o) => o.mode == Mode.walkin).single.percent, equals(15.0));
      expect(fbSw.offers.where((o) => o.mode == Mode.booking), isEmpty);

      // 5. WebView inspection scripts handle hyphenated WALK-IN, District allOffers, and block generic flat% leak
      final distInspect = PlatformSessionService.buildVenueInspectionScript('district');
      final swInspect = PlatformSessionService.buildVenueInspectionScript('swiggy', hasSwiggyOne: false);
      expect(distInspect, contains('"allOffers":['));
      expect(distInspect, contains('hasSwiggyOne = false'));
      expect(swInspect, contains('WALK[-_ ]?IN'));
      expect(swInspect, isNot(contains(r'|via\s*magicpay|payeazy|flat\s*\d+%')));
    });
  });

  group('All 6 New Enhancements', () {
    test('OfferDetail.isVoucher round-trips & direct offers outrank Magicpin vouchers in merger', () {
      const v = OfferDetail(percentage: 57.0, isVoucher: true, description: 'Up to 57% Vouchers');
      final restored = OfferDetail.fromJson(v.toJson());
      expect(restored.isVoucher, isTrue);
      expect(restored.percentage, equals(57.0));

      final mpVoucherRest = Restaurant(
        id: 'magicpin_v1',
        name: 'Cafe Mescolatte',
        cuisine: 'Cafe',
        area: 'NIT',
        city: 'Faridabad',
        distanceKm: 0.6,
        rating: 4.1,
        priceForTwo: 400.0,
        lat: 28.4001,
        lng: 77.3101,
        hasVerifiedCoords: true,
        platformOffers: {
          'magicpin': PlatformDiningOffer(
            platformKey: 'magicpin',
            platformName: 'Magicpin',
            walkIn: v,
            preBook: const OfferDetail(),
            payBillDeepLink: 'magicpin://profilemerchant?userId=101',
            payBillWebUrl: 'https://magicpin.in/profilemerchant?userId=101',
          ),
        },
      );
      final distDirectRest = _makeRest(
        id: 'district_d1',
        name: 'Cafe Mescolatte Direct',
        platformKey: 'district',
        walkinPct: 20.0,
        lat: 28.40012,
        lng: 77.31012,
      );
      final merged = RestaurantMerger.mergeLists(
        [distDirectRest],
        [mpVoucherRest],
      );
      expect(merged.length, equals(1));
      expect(merged.first.platformOffers['magicpin']?.walkIn.isVoucher, isTrue);
      expect(merged.first.name, equals('Cafe Mescolatte Direct'));
    });

    test('BookingSlot filters Pre-book quotes & Membership unlocks Prime / Swiggy One savings', () {
      const page = PageOffers(
        site: Site.swiggy,
        name: 'Slot & One Bistro',
        offers: [
          Offer(
            site: Site.swiggy,
            mode: Mode.booking,
            title: '35% OFF Lunch Table',
            percent: 35,
            slots: {BookingSlot.lunch},
          ),
          Offer(
            site: Site.swiggy,
            mode: Mode.booking,
            title: '20% OFF Dinner Table',
            percent: 20,
            slots: {BookingSlot.dinner},
          ),
          Offer(
            site: Site.swiggy,
            mode: Mode.booking,
            title: '40% OFF Swiggy One Exclusive',
            percent: 40,
            needsOne: true,
          ),
        ],
        bank: [],
      );
      final base = Settings(cards: const [], hasSwiggyOne: false);
      final withOne = Settings(cards: const [], hasSwiggyOne: true);
      final wallet = Wallet(const []);

      final allLunch = quoteFor(
        page: page,
        mode: Mode.booking,
        bill: 2000,
        settings: base,
        wallet: wallet,
        bookingSlot: BookingSlot.lunch,
      );
      final dinnerOnly = quoteFor(
        page: page,
        mode: Mode.booking,
        bill: 2000,
        settings: base,
        wallet: wallet,
        bookingSlot: BookingSlot.dinner,
      );
      final memberQuote = quoteFor(
        page: page,
        mode: Mode.booking,
        bill: 2000,
        settings: withOne,
        wallet: wallet,
        bookingSlot: BookingSlot.dinner,
      );
      expect(allLunch.quote!.offer.percent, equals(35.0));
      expect(dinnerOnly.quote!.offer.percent, equals(20.0));
      expect(memberQuote.quote!.offer.percent, equals(40.0));
    });

    testWidgets('CompareBillControls shows time-aware Breakfast/Lunch/Dinner and date chips only in Pre-book mode', (tester) async {
      final billCtrl = TextEditingController(text: '1500');
      addTearDown(billCtrl.dispose);
      final threePmToday = DateTime(2026, 12, 24, 15, 0);
      final today = DateTime(2026, 12, 24);
      final tomorrow = DateTime(2026, 12, 25);

      expect(BookingSlotInfo.defaultForTime(DateTime(2026, 12, 24, 9, 0)), equals(BookingSlot.breakfast));
      expect(BookingSlotInfo.defaultForTime(threePmToday), equals(BookingSlot.lunch));
      expect(BookingSlotInfo.defaultForTime(DateTime(2026, 12, 24, 19, 0)), equals(BookingSlot.dinner));

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CompareBillControls(
            mode: Mode.walkin,
            onModeChanged: (_) {},
            billController: billCtrl,
            isLoading: false,
            onCompare: () {},
            onInputsChanged: () {},
            paymentMethod: PaymentMethodMode.upi,
            onPaymentMethodChanged: (_) {},
            selectedDate: today,
            onDateChanged: (_) {},
            nowOverride: threePmToday,
            bookingSlot: BookingSlot.lunch,
            onSlotChanged: (_) {},
          ),
        ),
      ));
      expect(find.text('Payment Method'), findsOneWidget);
      expect(find.text('My Cards'), findsOneWidget);
      expect(find.text('UPI'), findsOneWidget);
      expect(find.text('Wallet'), findsOneWidget);
      expect(find.text('HDFC'), findsNothing);
      expect(find.text('All Cards'), findsNothing);
      expect(find.text('No Card'), findsNothing);
      expect(find.text('Split'), findsNothing);
      expect(find.text('Breakfast'), findsNothing);
      expect(find.text('Lunch'), findsNothing);

      // Today at 3:00 PM: Breakfast MUST be disabled; Lunch & Dinner enabled
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CompareBillControls(
            mode: Mode.booking,
            onModeChanged: (_) {},
            billController: billCtrl,
            isLoading: false,
            onCompare: () {},
            onInputsChanged: () {},
            paymentMethod: PaymentMethodMode.wallet,
            hasSavedWallets: true,
            onPaymentMethodChanged: (_) {},
            selectedDate: today,
            onDateChanged: (_) {},
            nowOverride: threePmToday,
            bookingSlot: BookingSlot.lunch,
            onSlotChanged: (_) {},
          ),
        ),
      ));
      expect(find.text('All Slots'), findsNothing);
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Tomorrow'), findsOneWidget);
      expect(find.text('Date'), findsOneWidget);
      expect(find.text('Breakfast'), findsOneWidget);
      expect(find.text('Lunch'), findsOneWidget);
      expect(find.text('Dinner'), findsOneWidget);

      final breakfastChipToday = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Breakfast'));
      final lunchChipToday = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Lunch'));
      final dinnerChipToday = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Dinner'));
      expect(breakfastChipToday.onSelected, isNull);
      expect(lunchChipToday.onSelected, isNotNull);
      expect(dinnerChipToday.onSelected, isNotNull);

      // Tomorrow: Breakfast, Lunch, Dinner are ALL enabled
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CompareBillControls(
            mode: Mode.booking,
            onModeChanged: (_) {},
            billController: billCtrl,
            isLoading: false,
            onCompare: () {},
            onInputsChanged: () {},
            paymentMethod: PaymentMethodMode.upi,
            onPaymentMethodChanged: (_) {},
            selectedDate: tomorrow,
            onDateChanged: (_) {},
            nowOverride: threePmToday,
            bookingSlot: BookingSlot.breakfast,
            onSlotChanged: (_) {},
          ),
        ),
      ));
      final breakfastChipTmrw = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Breakfast'));
      final lunchChipTmrw = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Lunch'));
      final dinnerChipTmrw = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Dinner'));
      expect(breakfastChipTmrw.onSelected, isNotNull);
      expect(lunchChipTmrw.onSelected, isNotNull);
      expect(dinnerChipTmrw.onSelected, isNotNull);
    });

    test('WebView parity: mode-aware fees, cover charges, non-Prime guard, MagicPay cap & PaymentMethod separation', () async {
      // 1. Booking fees across all 4 platforms default to ₹0; Walk-in matches checkout fees (EazyDiner ₹20)
      final defaultSettings = Settings();
      expect(defaultSettings.convenienceFee(Site.eazydiner, Mode.booking), equals(0.0));
      expect(defaultSettings.convenienceFee(Site.district, Mode.booking), equals(0.0));
      expect(defaultSettings.convenienceFee(Site.swiggy, Mode.booking), equals(0.0));
      expect(defaultSettings.convenienceFee(Site.magicpin, Mode.booking), equals(0.0));
      expect(defaultSettings.convenienceFee(Site.eazydiner, Mode.walkin), equals(20.0));

      // 2. Redeemable booking cover charge does NOT inflate net payNow
      const swPageCover = PageOffers(
        site: Site.swiggy,
        name: 'United Coffee House',
        offers: [
          Offer(
            site: Site.swiggy,
            mode: Mode.booking,
            title: 'Flat 40% off on Total Bill',
            percent: 40.0,
            fee: 25.0,
            feeAdjustedAgainstBill: true,
          ),
        ],
        bank: [],
      );
      final swBookQ = quoteFor(
        page: swPageCover,
        mode: Mode.booking,
        bill: 1500.0,
        settings: Settings(cards: const [], paymentMode: PaymentMethodMode.upi),
        wallet: Wallet(const []),
      ).quote!;
      expect(swBookQ.coverCharge, equals(25.0));
      expect(swBookQ.fee, equals(0.0));
      expect(swBookQ.payNow, equals(900.0));

      // 3. EazyDiner Prime does NOT fabricate 25% OFF on 0%-regular non-Prime outlets
      const ezNonPrime = PageOffers(
        site: Site.eazydiner,
        name: 'Barbeque Nation',
        primeEligible: false,
        offers: [
          Offer(site: Site.eazydiner, mode: Mode.booking, title: 'Book Table', percent: 0, fee: 0, primeEligible: false),
        ],
        bank: [],
      );
      final ezBookQ = quoteFor(
        page: ezNonPrime,
        mode: Mode.booking,
        bill: 1500.0,
        settings: Settings(hasEazyDinerPrime: true, cards: const [], paymentMode: PaymentMethodMode.upi),
        wallet: Wallet(const []),
      ).quote!;
      expect(ezBookQ.flatDisc, equals(0.0));
      expect(ezBookQ.payNow, equals(1500.0));

      // 4. MagicPay live balance cap & ~2% fee + GST parity
      const mpPage = PageOffers(
        site: Site.magicpin,
        name: 'Culinaire',
        offers: [
          Offer(site: Site.magicpin, mode: Mode.walkin, title: '40% MagicPay', percent: 40.0),
        ],
        bank: [],
      );
      final mpLiveQ = quoteFor(
        page: mpPage,
        mode: Mode.walkin,
        bill: 2000.0,
        settings: Settings(cards: const [], paymentMode: PaymentMethodMode.upi),
        wallet: Wallet([CreditLot(id: 'mp', site: Site.magicpin, amount: 516.0)]),
        capMagicPayByBalance: true,
      ).quote!;
      expect(mpLiveQ.flatDisc, equals(516.0));
      expect(mpLiveQ.fee, closeTo(10.35, 0.1));
      expect(mpLiveQ.payNow, closeTo(1494.35, 0.1));

      // 5. PaymentMethod defaults to UPI when no cards in Settings, and separates UPI vs Wallet vs Cards cleanly
      final emptyOfferService = OfferService();
      final derivedSettings = await emptyOfferService.loadSettings();
      expect(derivedSettings.paymentMode, equals(PaymentMethodMode.upi));

      await AccountStorageService.saveUserWallets(['MobiKwik']);
      final walletSettings = await emptyOfferService.loadSettings();
      expect(walletSettings.wallets, contains('mobikwik'));

      const ezWithPayments = PageOffers(
        site: Site.eazydiner,
        name: 'PayEazy Venue',
        primeEligible: true,
        offers: [
          Offer(site: Site.eazydiner, mode: Mode.walkin, title: '20% PayEazy', percent: 20, fee: 20, primeEligible: true),
        ],
        bank: [
          BankOffer(
            site: Site.eazydiner,
            title: 'UPI Offer — Flat 2% Off',
            percent: 2,
            cap: 1000,
            couponCode: 'UPI1000',
            matchText: 'upi offer',
            kind: PaymentKind.upi,
          ),
          BankOffer(
            site: Site.eazydiner,
            title: 'Mobikwik UPI — Cashback upto ₹400',
            flat: 400,
            minBill: 1500,
            cashback: true,
            couponCode: 'MOBIKWIKUPI',
            matchText: 'mobikwik upi',
            kind: PaymentKind.wallet,
          ),
          BankOffer(
            site: Site.eazydiner,
            title: 'IndusInd Bank 20% Off',
            percent: 20,
            cap: 500,
            couponCode: 'INDUSINDPC500',
            matchText: 'indusind',
            kind: PaymentKind.card,
          ),
        ],
      );

      final upiQuote = quoteFor(
        page: ezWithPayments,
        mode: Mode.walkin,
        bill: 2000,
        settings: Settings(cards: const [], wallets: const ['mobikwik'], paymentMode: PaymentMethodMode.upi),
        wallet: Wallet(const []),
      ).quote!;
      expect(upiQuote.bank?.couponCode, equals('UPI1000'));
      expect(upiQuote.cashbackOffer, isNull); // Branded MobiKwik cashback does NOT pollute generic UPI

      final walletQuote = quoteFor(
        page: ezWithPayments,
        mode: Mode.walkin,
        bill: 2000,
        settings: Settings(cards: const [], wallets: const ['mobikwik'], paymentMode: PaymentMethodMode.wallet),
        wallet: Wallet(const []),
      ).quote!;
      expect(walletQuote.bank, isNull);
      expect(walletQuote.cashbackOffer?.couponCode, equals('MOBIKWIKUPI'));
      expect(walletQuote.cashbackLater, equals(400.0));

      final cardQuote = quoteFor(
        page: ezWithPayments,
        mode: Mode.walkin,
        bill: 2000,
        settings: Settings(cards: const ['indusind eazydiner card'], wallets: const [], paymentMode: PaymentMethodMode.cards),
        wallet: Wallet(const []),
      ).quote!;
      expect(cardQuote.bank?.couponCode, equals('INDUSINDPC500'));
    });

    testWidgets('ConnectedAccountsScreen renders My Wallets section alongside My Bank Cards', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: ConnectedAccountsScreen()),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('My Wallets & Payment Apps'), 250);
      expect(find.text('My Wallets & Payment Apps'), findsOneWidget);
      expect(find.text('Add Wallet'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('MobiKwik'), 250);
      expect(find.text('Paytm'), findsOneWidget);
      expect(find.text('MobiKwik'), findsOneWidget);
    });

    test('Promo code extraction & Dense Mall Clustering work as expected', () {
      expect(
        LiveCompareScreen.extractPromoCode('HDFC Bank Cards 15% Off (code HDFC150)'),
        equals('HDFC150'),
      );
      expect(
        LiveCompareScreen.extractPromoCode('No coupon required'),
        isNull,
      );

      final ezPayload = jsonEncode({
        'props': {
          'pageProps': {
            'detailPageV2': {
              'data': {
                'name': 'Mall Kitchen',
                'offers': {
                  'best_walkin': {
                    'discount': {'type': 'percentage', 'value': 20},
                  },
                  'payment_offers': {
                    'coupons': [
                      {
                        'name': 'IndusInd Bank',
                        'title': 'Flat 25% off',
                        'coupon_code': 'INDUS25',
                        'applicable_cards': 'IndusInd EazyDiner Card',
                        'payment_method': 'Card',
                        'discount': {'type': 'percentage', 'value': 25, 'maximum_discount': 500},
                      },
                    ],
                  },
                },
              },
            },
          },
        },
      });
      final ezPage = parseOffers(Site.eazydiner, '<script id="__NEXT_DATA__">$ezPayload</script>');
      expect(ezPage.bank.single.couponCode, equals('INDUS25'));

      final mallA = _makeRest(id: 'm1', name: 'Cafe A', walkinPct: 15, lat: 28.4000, lng: 77.3100);
      final mallB = _makeRest(id: 'm2', name: 'Cafe B', walkinPct: 35, lat: 28.4002, lng: 77.3102);
      final distant = _makeRest(id: 'd1', name: 'Far Bistro', walkinPct: 20, lat: 28.4050, lng: 77.3150);

      final clusters = NearbyMapView.groupMallClusters([mallA, mallB, distant]);
      expect(clusters.length, equals(2));
      final mallCluster = clusters.firstWhere((c) => c.isMulti);
      expect(mallCluster.count, equals(2));
      expect(mallCluster.lead.id, equals('m2'));
      expect(mallCluster.maxDiscount, equals(35.0));

      const outcome = PlatformWebOutcome(connected: true, launchedNativeApp: true);
      expect(outcome.launchedNativeApp, isTrue);
    });

    test('True-price parity: zero fake fallback bank/cashback, stale deletion fix, per-guest cover, paymentMode persistence & flat History snapshots', () async {
      // 1. Fallback builders must NOT fabricate bank/wallet discounts or 10% earnPercent
      for (final s in Site.values) {
        final fb = buildFallbackOffersForSite(s, customWalkinPercent: 20, customBookingPercent: 25);
        expect(fb.bank, isEmpty, reason: '${s.name} fallback must not invent bank/wallet offers');
        expect(fb.earnPercent, equals(0.0), reason: '${s.name} fallback must not invent earnPercent');
      }

      // 2. Magicpin regex fallback must NOT fabricate bank/UPI/10% cashback offers
      final mpFallbackPage = parseOffers(
        Site.magicpin,
        '<html><head><title>Cafe Test | Magicpin</title></head><body>{"magicpayPercent":30}</body></html>',
      );
      expect(mpFallbackPage.bank, isEmpty);
      expect(mpFallbackPage.earnPercent, equals(0.0));
      expect(mpFallbackPage.offers.single.percent, equals(30.0));

      // 3. District extractor must NOT invent 10% cashback when absent from HTML
      final distNoCb = parseOffers(
        Site.district,
        '<meta property="og:title" content="Quiet Bistro | Delhi" />'
        '<script>self.__next_f.push([1,${jsonEncode('"allOffers":[{"title":"Valid all day","subTitle":"No booking","offerTitle":"FLAT 15% OFF"}],"bankOffers":[]')}])</script>',
      );
      expect(distNoCb.earnPercent, equals(0.0));

      // 4. Deleting all wallets/cards clears stale keywords in loadSettings() & preserves paymentMode
      final svc = OfferService();
      await AccountStorageService.saveUserWallets(['MobiKwik']);
      final s1 = await svc.loadSettings();
      s1.wallets = const ['mobikwik'];
      s1.paymentMode = PaymentMethodMode.wallet;
      await svc.saveSettings(s1);
      final restoredWalletMode = await svc.loadSettings();
      expect(restoredWalletMode.paymentMode, equals(PaymentMethodMode.wallet));
      expect(restoredWalletMode.wallets, contains('mobikwik'));

      await AccountStorageService.saveUserWallets(const []);
      final afterDelete = await svc.loadSettings();
      expect(afterDelete.wallets, isEmpty);

      // 5. Settings JSON persists paymentMode cleanly
      final encoded = Settings(cards: const ['hdfc'], paymentMode: PaymentMethodMode.wallet).toJson();
      final decoded = Settings.fromJson(encoded);
      expect(decoded.paymentMode, equals(PaymentMethodMode.wallet));

      // 6. Per-guest cover charge scales by guests without inflating net payNow
      const perGuestCoverPage = PageOffers(
        site: Site.district,
        name: 'Group Table Lounge',
        offers: [
          Offer(
            site: Site.district,
            mode: Mode.booking,
            title: '20% OFF Pre-book',
            percent: 20,
            fee: 100,
            feeAdjustedAgainstBill: true,
            feePerGuest: true,
          ),
        ],
        bank: [],
      );
      final groupQ = quoteFor(
        page: perGuestCoverPage,
        mode: Mode.booking,
        bill: 4000,
        guests: 4,
        settings: Settings(cards: const [], paymentMode: PaymentMethodMode.upi),
        wallet: Wallet(const []),
      ).quote!;
      expect(groupQ.coverCharge, equals(400.0));
      expect(groupQ.fee, equals(0.0));
      expect(groupQ.payNow, equals(3200.0));

      // 7. History SavedDineOutComparison preserves flat discounts, credits & coverCharge
      const flatSnap = DineOutQuote(
        id: 'eazydiner',
        platformName: 'EazyDiner',
        offerType: OfferType.walkIn,
        platformFlatDiscount: 300,
        bankFlatDiscount: 200,
        creditsApplied: 100,
        coverCharge: 200,
        convenienceFee: 20,
        cashbackValue: 50,
      );
      final roundTrip = DineOutQuote.fromMap(flatSnap.toMap());
      expect(roundTrip.platformFlatDiscount, equals(300.0));
      expect(roundTrip.bankFlatDiscount, equals(200.0));
      expect(roundTrip.creditsApplied, equals(100.0));
      expect(roundTrip.coverCharge, equals(200.0));

      final comp = SavedDineOutComparison(
        id: 'snap_1',
        restaurantName: 'Parity Test',
        totalBill: 2000,
        notEligibleAmount: 0,
        createdAt: DateTime(2026, 12, 24),
        quotes: [roundTrip],
      );
      final b = comp.evaluation.rankedBreakdowns.single;
      expect(b.platformDiscount, equals(300.0));
      expect(b.bankDiscount, equals(200.0));
      expect(b.creditsApplied, equals(100.0));
      expect(b.coverCharge, equals(200.0));
      // 2000 - 300 - 200 - 100 + 20 = 1420 payable; - 50 cashback = 1370 effective
      expect(b.payable, equals(1420.0));
      expect(b.effectiveCost, equals(1370.0));

      // 8. Logged-out PlatformAccount defaults contain zero fake cards or memberships
      final defSw = PlatformAccount.defaultSwiggy();
      expect(defSw.savedCards, isEmpty);
      expect(defSw.membership, equals('None'));
      final defMp = PlatformAccount.defaultMagicpin();
      expect(defMp.savedCards, isEmpty);
      expect(defMp.membership, equals('None'));
    });

    testWidgets('CompareBillControls renders Pre-book guests stepper without Drinks or Split controls', (tester) async {
      final billCtrl = TextEditingController(text: '2000');
      addTearDown(billCtrl.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CompareBillControls(
            mode: Mode.booking,
            onModeChanged: (_) {},
            billController: billCtrl,
            isLoading: false,
            onCompare: () {},
            onInputsChanged: () {},
            paymentMethod: PaymentMethodMode.upi,
            onPaymentMethodChanged: (_) {},
            selectedDate: DateTime(2026, 12, 24),
            onDateChanged: (_) {},
            nowOverride: DateTime(2026, 12, 24, 15, 0),
            bookingSlot: BookingSlot.lunch,
            onSlotChanged: (_) {},
            guests: 4,
            onGuestsChanged: (_) {},
          ),
        ),
      ));
      expect(find.text('4 guests'), findsOneWidget);
      expect(find.text('+ Drinks / Non-eligible'), findsNothing);
      expect(find.text('Alcohol / Excluded ₹'), findsNothing);
      expect(find.text('Split'), findsNothing);
    });

    test('Payment-page WebVenueLiveState parsing & Swiggy targetDate day selection', () {
      final checkoutState = PlatformSessionService.parseVenueInspectionResult(
        'eazydiner',
        jsonEncode({
          'loaded': true,
          'hasPayBill': true,
          'hasBookSeat': true,
          'isUnavailable': false,
          'walkinPercent': 25,
          'exactPayableTotal': 1145,
          'exactDiscountAmount': 375,
          'exactFeeAmount': 20,
          'retrievedFromPaymentPage': true,
          'paymentPageUnavailable': false,
          'availableSlots': ['lunch', 'dinner'],
        }),
      );
      expect(checkoutState, isNotNull);
      expect(checkoutState!.exactPayableTotal, equals(1145.0));
      expect(checkoutState.exactDiscountAmount, equals(375.0));
      expect(checkoutState.exactFeeAmount, equals(20.0));
      expect(checkoutState.retrievedFromPaymentPage, isTrue);
      expect(checkoutState.paymentPageUnavailable, isFalse);
      expect(checkoutState.availableSlots, equals(['lunch', 'dinner']));

      final distAppOnly = PlatformSessionService.parseVenueInspectionResult(
        'district',
        jsonEncode({
          'loaded': true,
          'hasPayBill': true,
          'hasBookSeat': true,
          'isUnavailable': false,
          'walkinPercent': 25,
          'retrievedFromPaymentPage': false,
          'paymentPageUnavailable': true,
        }),
      );
      expect(distAppOnly!.paymentPageUnavailable, isTrue);
      expect(distAppOnly.retrievedFromPaymentPage, isFalse);

      // Swiggy multi-day selection picks Tomorrow entry when targetDate is tomorrow
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      final tomorrowIso =
          '${tomorrow.year.toString().padLeft(4, '0')}-${tomorrow.month.toString().padLeft(2, '0')}-${tomorrow.day.toString().padLeft(2, '0')}';
      final multiDayPayload = jsonEncode({
        'props': {
          'pageProps': {
            'widgetResponse': {
              'cards': [
                {
                  'card': {
                    'card': {
                      '@type': 'type.googleapis.com/DealAndOfferInfo',
                      'dayWiseOfferInfo': [
                        {
                          'title': 'Today',
                          'tabsOfferInfo': {
                            'offersTab': [
                              {
                                'tabInfo': {'id': 'PREBOOK'},
                                'tabOffers': {
                                  'offers': [
                                    {'isAvailable': true, 'title': 'Flat 20% off Lunch', 'description': 'Today only'},
                                  ],
                                },
                              },
                            ],
                          },
                        },
                        {
                          'date': tomorrowIso,
                          'title': 'Tomorrow',
                          'tabsOfferInfo': {
                            'offersTab': [
                              {
                                'tabInfo': {'id': 'PREBOOK'},
                                'tabOffers': {
                                  'offers': [
                                    {'isAvailable': true, 'title': 'Flat 45% off Breakfast', 'description': 'Tomorrow special'},
                                  ],
                                },
                              },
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
      final parsedTmrw = parseOffers(
        Site.swiggy,
        '<script id="__NEXT_DATA__">$multiDayPayload</script>',
        now: tomorrow,
      );
      expect(parsedTmrw.offers.first.percent, equals(45.0));
      expect(parsedTmrw.offers.first.slots, contains(BookingSlot.breakfast));
    });

    test('Custom walk-in fee isolation, District /book selectors, tomorrow SSR filter & History booking metadata', () {
      // 1. Custom Walk-in convenience fee never leaks into Pre-book (stays ₹0)
      final customSettings = Settings(customFees: {Site.district: 39.0});
      expect(customSettings.convenienceFee(Site.district, Mode.walkin), equals(39.0));
      expect(customSettings.convenienceFee(Site.district, Mode.booking), equals(0.0));
      expect(Settings.defaultWalkinFee(Site.district), equals(29.0));

      // 2. District /book navigation & inspection scripts target real dropdown + mealtime + offer containers
      //    and only click interactive elements (never heading div wrappers) via SPA .click()
      final navJs = PlatformSessionService.buildBookingNavigateScript(
        'district',
        targetDateIso: '2026-12-25',
        guests: 2,
        targetSlot: 'lunch',
      );
      expect(navJs, contains('aria-haspopup="menu"'));
      expect(navJs, contains('aria-expanded'));
      expect(navJs, contains('role="menuitem"'));
      expect(navJs, contains('#tr-mealtime-section [role="button"]'));
      expect(navJs, contains('[data-role="button"]'));
      expect(navJs, contains('pointerdown'));
      expect(navJs, contains('__pbDistGuestPicked'));
      expect(navJs, isNot(contains('location.assign')));
      expect(navJs, contains('0?'));

      final inspectJs = PlatformSessionService.buildVenueInspectionScript(
        'district',
        isBooking: true,
        targetDateIso: '2026-12-25',
        targetSlot: 'lunch',
      );
      expect(inspectJs, contains('#tr-mealtime-section [role="button"]'));
      expect(inspectJs, contains('#tr-offer-section .tile-item'));
      expect(inspectJs, contains('0?'));
      expect(inspectJs, contains('hasBookSeat = true'));

      // 3. District extractor skips today-only pre-book offers when tomorrow is selected and non-today offers exist
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      final distStream = jsonEncode(
        '"allOffers":['
        '{"title":"Today only","subTitle":"From 6 PM","offerTitle":"FLAT 10% OFF"},'
        '{"title":"Tomorrow special","subTitle":"Lunch slots","offerTitle":"FLAT 40% OFF"}'
        '],"bankOffers":[]',
      );
      final distTmrw = parseOffers(
        Site.district,
        '<meta property="og:title" content="Test Club | Noida" />'
        '<script>self.__next_f.push([1,$distStream])</script>',
        now: tomorrow,
      );
      expect(distTmrw.offers.single.percent, equals(40.0));

      // 4. SavedDineOutComparison persists bookingDate & bookingSlot cleanly
      final saved = SavedDineOutComparison(
        id: 'bk_1',
        restaurantName: 'ILLUZION Luxe Club',
        totalBill: 2000,
        notEligibleAmount: 0,
        bookingDate: DateTime(2026, 12, 25),
        bookingSlot: 'dinner',
        createdAt: DateTime(2026, 12, 24, 20, 0),
        quotes: const [
          DineOutQuote(id: 'district', platformName: 'District', offerType: OfferType.preBook, platformOfferPercent: 50),
        ],
      );
      final restored = SavedDineOutComparison.fromJson(saved.toJson());
      expect(restored.bookingDate, equals(DateTime(2026, 12, 25)));
      expect(restored.bookingSlot, equals('dinner'));
    });

    test('Display helpers: alias title, far-city distance, synthetic Menu match tag filter & History mode filters', () async {
      final mergedVenue = Restaurant(
        id: 'district_illuzion',
        name: 'Oscar Luxe Club',
        aliases: const ['ILLUZION Luxe Club', 'Gardens Galleria'],
        cuisine: 'Multi-Cuisine',
        area: 'Gardens Galleria Mall',
        city: 'noida',
        distanceKm: 160.9,
        rating: 4.3,
        priceForTwo: 1500,
        tags: const ['Menu match: illuzion luxe club', 'North Indian'],
        platformOffers: const {},
      );

      // 1. Searched alias becomes card title, original name moves into Also:
      final titleMeta = RestaurantDisplayHelpers.resolveDisplayTitle(
        restaurant: mergedVenue,
        rawQuery: 'illuzion luxe club',
        isNameMatch: false,
      );
      expect(titleMeta.title, equals('ILLUZION Luxe Club'));
      expect(titleMeta.otherAliases.first, equals('Oscar Luxe Club'));

      // 2. Far-away city label renders cleanly & prefers venue area over stale query city
      expect(
        RestaurantDisplayHelpers.formatDistanceWithCity(160.9, 'noida', '160.9 km away'),
        equals('Noida • 160.9 km'),
      );
      expect(
        RestaurantDisplayHelpers.formatDistanceWithCity(
          151.3,
          'Noida',
          '151.3 km away',
          area: 'Janakpuri, West Delhi',
        ),
        equals('West Delhi • 151.3 km'),
      );
      expect(
        RestaurantDisplayHelpers.formatDistanceWithCity(2.4, 'noida', '2.4 km away'),
        equals('2.4 km away'),
      );

      // 2b. LocationResolver.inferVenueCity resolves EazyDiner, District, Swiggy slugs cleanly
      expect(
        LocationResolver.inferVenueCity(
          area: 'Janakpuri, West Delhi',
          urlSlug: 'delhi-ncr/castles-barbeque-janakpuri-west-delhi-693053',
          fallbackCity: 'Noida',
        ),
        equals('West Delhi'),
      );
      expect(
        LocationResolver.inferVenueCity(
          area: 'Spectrum Metro Mall, Sector 75',
          urlSlug: '/ncr/the-barbeque-company-sector-75-noida',
          fallbackCity: 'Delhi NCR',
        ),
        equals('Noida'),
      );
      expect(
        LocationResolver.inferVenueCity(
          area: 'DLF Mall of India',
          urlSlug: 'noida-1',
          fallbackCity: 'Delhi NCR',
        ),
        equals('Noida'),
      );
      expect(
        LocationResolver.inferVenueCity(
          explicitCity: 'Delhi NCR',
          area: 'Indirapuram, Ghaziabad',
          fallbackCity: 'Noida',
        ),
        equals('Ghaziabad'),
      );

      // 3. Synthetic 'Menu match: ...' tags NEVER trigger the Serves badge
      final dhabaWithSyntheticTag = _makeRest(
        id: 'sw_dhaba',
        name: 'Gulab Deluxe Dhaba',
        area: 'Ladwa',
      );
      final dhabaWithTag = Restaurant(
        id: dhabaWithSyntheticTag.id,
        name: dhabaWithSyntheticTag.name,
        cuisine: 'Dining & Cafe',
        area: 'Ladwa',
        city: 'Ladwa',
        distanceKm: 0.7,
        rating: 4.6,
        priceForTwo: 1400,
        tags: const ['Menu match: illuzion luxe club'],
        platformOffers: const {},
      );
      expect(
        RestaurantDisplayHelpers.shouldShowCuisineMatchBadge(
          restaurant: dhabaWithTag,
          rawQuery: 'illuzion luxe club',
          isNameMatch: false,
        ),
        isFalse,
      );
      expect(
        RestaurantDisplayHelpers.shouldShowCuisineMatchBadge(
          restaurant: mergedVenue,
          rawQuery: 'north indian',
          isNameMatch: false,
        ),
        isTrue,
      );

      // 4. EazyDiner & Swiggy scripts carry untimed-deal guards for availableSlots
      final ezJs = PlatformSessionService.buildVenueInspectionScript('eazydiner', isBooking: true);
      expect(ezJs, contains('ezHasUntimedDeal'));
      final swJs = PlatformSessionService.buildVenueInspectionScript('swiggy', isBooking: true);
      expect(swJs, contains('swHasUntimedPrebook'));
    });

    testWidgets('History screen filters Walk-in vs Pre-book comparisons cleanly', (tester) async {
      const svc = HistoryStorageService();
      await svc.saveDineOutComparison(SavedDineOutComparison(
        id: 'w_1',
        restaurantName: 'Walkin Bistro',
        totalBill: 1500,
        notEligibleAmount: 0,
        createdAt: DateTime(2026, 12, 24, 18, 0),
        quotes: const [
          DineOutQuote(id: 'eazydiner', platformName: 'EazyDiner', offerType: OfferType.walkIn, platformOfferPercent: 20),
        ],
      ));
      await svc.saveDineOutComparison(SavedDineOutComparison(
        id: 'p_1',
        restaurantName: 'Prebook Lounge',
        totalBill: 2000,
        notEligibleAmount: 0,
        bookingDate: DateTime(2026, 12, 25),
        bookingSlot: 'dinner',
        createdAt: DateTime(2026, 12, 24, 19, 0),
        quotes: const [
          DineOutQuote(id: 'district', platformName: 'District', offerType: OfferType.preBook, platformOfferPercent: 50),
        ],
      ));

      await tester.pumpWidget(const MaterialApp(home: DineOutHistoryScreen(storageService: svc)));
      await tester.pumpAndSettle();
      expect(find.text('Walkin Bistro'), findsOneWidget);
      expect(find.text('Prebook Lounge'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Pre-book'));
      await tester.pumpAndSettle();
      expect(find.text('Prebook Lounge'), findsOneWidget);
      expect(find.text('Walkin Bistro'), findsNothing);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Walk-in'));
      await tester.pumpAndSettle();
      expect(find.text('Walkin Bistro'), findsOneWidget);
      expect(find.text('Prebook Lounge'), findsNothing);

      // Verify empty filter text never shows 'No results for ""'
      await tester.enterText(find.byType(TextField), '');
      await svc.deleteDineOutComparison('w_1');
      await tester.pumpWidget(const MaterialApp(home: DineOutHistoryScreen(storageService: svc)));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Walk-in'));
      await tester.pumpAndSettle();
      expect(find.text('No Walk-in comparisons yet'), findsOneWidget);
      expect(find.text('No results for ""'), findsNothing);
    });

    test('Verifier signature ignores bill in Pre-book, respects retryNonce, and OfferService prunes stale cache', () async {
      final bkSig1 = BackgroundVenueWebVerifier.buildSignature(
        url: 'https://www.district.in/dining/ncr/test',
        isBooking: true,
        hasSwiggyOne: false,
        billAmount: 1500,
        dateIso: '2026-12-26',
        guests: 2,
        bookingSlot: BookingSlot.lunch,
      );
      final bkSig2 = BackgroundVenueWebVerifier.buildSignature(
        url: 'https://www.district.in/dining/ncr/test',
        isBooking: true,
        hasSwiggyOne: false,
        billAmount: 3500,
        dateIso: '2026-12-26',
        guests: 2,
        bookingSlot: BookingSlot.lunch,
      );
      final bkSigRetry = BackgroundVenueWebVerifier.buildSignature(
        url: 'https://www.district.in/dining/ncr/test',
        isBooking: true,
        hasSwiggyOne: false,
        billAmount: 3500,
        dateIso: '2026-12-26',
        guests: 2,
        bookingSlot: BookingSlot.lunch,
        retryNonce: 1,
      );
      final wiSig1 = BackgroundVenueWebVerifier.buildSignature(
        url: 'https://www.eazydiner.com/payeazy-payment/ncr/test',
        isBooking: false,
        hasSwiggyOne: false,
        billAmount: 1500,
        dateIso: '2026-12-26',
        guests: 2,
        bookingSlot: BookingSlot.lunch,
      );
      final wiSig2 = BackgroundVenueWebVerifier.buildSignature(
        url: 'https://www.eazydiner.com/payeazy-payment/ncr/test',
        isBooking: false,
        hasSwiggyOne: false,
        billAmount: 3500,
        dateIso: '2026-12-26',
        guests: 2,
        bookingSlot: BookingSlot.lunch,
      );
      expect(bkSig1, equals(bkSig2));
      expect(bkSigRetry, isNot(equals(bkSig2)));
      expect(wiSig1, isNot(equals(wiSig2)));

      final svc = OfferService();
      await svc.saveLinks('r_old', const [
        PlatformLink(Site.magicpin, 'https://magicpin.in/profilemerchant?userId=1', '1'),
      ]);
      await svc.saveLinks('r_new', const [
        PlatformLink(Site.magicpin, 'https://magicpin.in/profilemerchant?userId=2', '2'),
      ]);
      await svc.saveLinks('r_newest', const [
        PlatformLink(Site.magicpin, 'https://magicpin.in/profilemerchant?userId=3', '3'),
      ]);
      final prefs = await SharedPreferences.getInstance();
      final oldNow = DateTime.now();
      await prefs.setString(
        'platform_cache_index_v1',
        jsonEncode({
          'r_old': oldNow.subtract(const Duration(days: 45)).millisecondsSinceEpoch,
          'r_new': oldNow.subtract(const Duration(days: 1)).millisecondsSinceEpoch,
          'r_newest': oldNow.millisecondsSinceEpoch,
        }),
      );
      final pruned = await OfferService.pruneStalePlatformEntries(maxEntries: 2, now: oldNow);
      expect(pruned, equals(1));
      expect(prefs.containsKey('platform_links_v4_r_old'), isFalse);
      expect(prefs.containsKey('platform_links_v4_r_newest'), isTrue);

      final bundle = await svc.getRankedQuotesBundle(
        restaurantId: 'r_newest',
        bill: 1500,
        mode: Mode.walkin,
      );
      expect(bundle.links.single.id, equals('3'));
      expect(bundle.quotes, isNotEmpty);
    });

    test('v1.0.8: FeeConfig parsing, strict Prime eligibility, offer TTL/clear-on-0, WebView allowlist & APK SHA-256', () async {
      // 1. Centralized fees + safe comma rupee & rating parsing
      expect(FeeConfig.defaultWalkinFee(Site.district), equals(29.0));
      expect(FeeConfig.defaultWalkinFee(Site.swiggy), equals(25.0));
      expect(FeeConfig.defaultWalkinFee(Site.eazydiner), equals(20.0));
      expect(FeeConfig.defaultWalkinFee(Site.magicpin), equals(5.0));
      expect(FeeConfig.defaultBookingFee(Site.eazydiner), equals(0.0));
      expect(FeeConfig.parseRupeeAmount('₹1,200 for two'), equals(1200.0));
      expect(FeeConfig.parseRupeeAmount('₹2,450.50'), equals(2450.5));
      expect(FeeConfig.parseRupeeAmount(''), isNull);
      expect(FeeConfig.parseRating(null), equals(0.0));
      expect(FeeConfig.parseRating(6.2), equals(0.0));
      expect(FeeConfig.parseRating('4.4'), equals(4.4));

      // 2. EazyDiner Prime guarantee applies ONLY with explicit primeEligible evidence
      final nonPrimePage = const PageOffers(
        site: Site.eazydiner,
        offers: [
          Offer(site: Site.eazydiner, mode: Mode.walkin, title: '10% OFF', percent: 10, fee: 20),
        ],
        bank: [],
        primeEligible: false,
      );
      final nonPrimeQ = quoteFor(
        page: nonPrimePage,
        mode: Mode.walkin,
        bill: 1000,
        settings: Settings(hasEazyDinerPrime: true, cards: const []),
        wallet: Wallet(const []),
      ).quote!;
      expect(nonPrimeQ.flatDisc, equals(100.0));

      final primePage = const PageOffers(
        site: Site.eazydiner,
        offers: [
          Offer(
            site: Site.eazydiner,
            mode: Mode.walkin,
            title: '10% OFF',
            percent: 10,
            fee: 20,
            primeEligible: true,
          ),
        ],
        bank: [],
        primeEligible: true,
      );
      final primeQ = quoteFor(
        page: primePage,
        mode: Mode.walkin,
        bill: 1000,
        settings: Settings(hasEazyDinerPrime: true, cards: const []),
        wallet: Wallet(const []),
      ).quote!;
      expect(primeQ.flatDisc, equals(250.0));

      // 3. OfferService custom discount TTL (12h) & clear-on-0
      final svc = OfferService();
      final t0 = DateTime(2026, 12, 25, 10, 0);
      await svc.saveCustomPlatformOffers('ttl_1', Site.district, walkin: 40.0, booking: 30.0, now: t0);
      expect((await svc.loadCustomDiscounts('ttl_1', now: t0.add(const Duration(hours: 2))))['district_walkin'], equals(40.0));
      // Withdrawn offer (0%) clears immediately
      await svc.saveCustomPlatformOffers('ttl_1', Site.district, walkin: 0.0, now: t0.add(const Duration(hours: 3)));
      final afterClear = await svc.loadCustomDiscounts('ttl_1', now: t0.add(const Duration(hours: 3)));
      expect(afterClear.containsKey('district_walkin'), isFalse);
      expect(afterClear['district_booking'], equals(30.0));
      // Remaining offer expires after 12h TTL
      expect(await svc.loadCustomDiscounts('ttl_1', now: t0.add(const Duration(hours: 13))), isEmpty);

      // 4. WebView host allowlist blocks spoofing & unrelated external domains
      expect(PlatformSessionService.isAllowedPlatformHost('swiggy', Uri.parse('https://www.swiggy.com/dineout')), isTrue);
      expect(PlatformSessionService.isAllowedPlatformHost('eazydiner', Uri.parse('https://checkout.razorpay.com/v1')), isTrue);
      expect(PlatformSessionService.isAllowedPlatformHost('swiggy', Uri.parse('https://evil-swiggy.com/login')), isFalse);
      expect(PlatformSessionService.isAllowedPlatformHost('district', Uri.parse('https://phishing.example.org')), isFalse);

      // 5. APK release parser captures SHA-256 digest cleanly
      final validHex = 'a' * 64;
      final rel = AppUpdateService.parseReleasePayload({
        'tag_name': 'v1.0.8',
        'assets': [
          {
            'name': 'app-arm64-v8a-release.apk',
            'browser_download_url': 'https://example.com/app-arm64-v8a-release.apk',
            'size': 20000000,
            'digest': 'sha256:$validHex',
          },
        ],
      });
      expect(rel?.sha256, equals(validHex));
    });

    test('Batch 3: OfferRepo.lastCachedAt, loadWithMeta cache hit/force refresh & effectiveCost ranking', () async {
      var hits = 0;
      final swiggyNextData = jsonEncode({
        'props': {
          'pageProps': {
            'widgetResponse': {
              'cards': [
                {
                  'card': {
                    'card': {
                      '@type': 'type.googleapis.com/EntityInfoWithMasthead',
                      'info': {'name': 'Cache Test Bistro'},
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
                                    {'isAvailable': true, 'title': 'Flat 20% OFF', 'description': 'Valid Mon-Sun'},
                                  ],
                                },
                              },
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
      final html = '<html><body><script id="__NEXT_DATA__" type="application/json">$swiggyNextData</script>${' ' * 21000}</body></html>';
      final client = MockClient((_) async {
        hits++;
        return http.Response(html, 200);
      });
      final repo = OfferRepo(client);
      const link = PlatformLink(Site.swiggy, 'https://www.swiggy.com/restaurants/cache-test-123', '123');
      final day = DateTime(2026, 12, 25);

      expect(repo.lastCachedAt(link, now: day), isNull);
      final first = await repo.loadWithMeta(link, now: day);
      expect(first.fromCache, isFalse);
      expect(hits, equals(1));
      expect(repo.lastCachedAt(link, now: day), equals(first.fetchedAt));
      expect(
        repo.lastCachedAt(link, now: day, clockNow: first.fetchedAt.add(const Duration(minutes: 11))),
        isNull,
      );

      final second = await repo.loadWithMeta(link, now: day);
      expect(second.fromCache, isTrue);
      expect(second.fetchedAt, equals(first.fetchedAt));
      expect(hits, equals(1));

      final forced = await repo.loadWithMeta(link, force: true, now: day);
      expect(forced.fromCache, isFalse);
      expect(hits, equals(2));

      // Effective cost ranking flips winner when deferred cashback/points outweigh payNow gap
      const offer = Offer(site: Site.swiggy, mode: Mode.walkin, title: '20% OFF', percent: 20);
      final lowerPayNow = const Quote(
        site: Site.magicpin,
        mode: Mode.walkin,
        bill: 1500,
        offer: offer,
        flatDisc: 500,
        credit: 0,
        fee: 5,
        payNow: 1005,
      );
      final lowerEffective = const Quote(
        site: Site.swiggy,
        mode: Mode.walkin,
        bill: 1500,
        offer: offer,
        flatDisc: 470,
        credit: 0,
        fee: 25,
        payNow: 1055,
        earnLater: 120,
      );
      final byPayNow = [lowerEffective, lowerPayNow]..sort((a, b) => a.payNow.compareTo(b.payNow));
      final byEffective = [lowerPayNow, lowerEffective]
        ..sort((a, b) => a.effectiveCost.compareTo(b.effectiveCost));
      expect(byPayNow.first.site, equals(Site.magicpin));
      expect(byEffective.first.site, equals(Site.swiggy));
      expect(lowerEffective.effectiveCost, equals(935));
    });

    testWidgets('Batch 3: LiveCompareScreen shows sort toggle, freshness bar, and Add/Fix link validation', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        'custom_restaurant_offers_v2_batch3_cmp': jsonEncode({
          'magicpin_walkin': 25.0,
          'swiggy_walkin': 20.0,
        }),
        'custom_restaurant_offers_ts_v1_batch3_cmp': jsonEncode({
          'magicpin_walkin': nowMs,
          'swiggy_walkin': nowMs,
        }),
        'user_settings_v1': jsonEncode({
          'hasSwiggyOne': true,
          'hasEazyDinerPrime': false,
          'hasMagicPro': false,
          'cards': <String>[],
          'wallets': <String>[],
          'paymentMode': 'upi',
          'redeemPct': 100.0,
        }),
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: LiveCompareScreen(
            restaurantId: 'batch3_cmp',
            restaurantName: 'Batch3 Bistro',
            restaurantLat: 28.6315,
            restaurantLng: 77.2167,
            initialBill: 1500,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle(const Duration(milliseconds: 200));

      // Freshness bar + Pay Now / Effective sort chips
      expect(find.textContaining('Checked '), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Pay Now'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Effective'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Effective'));
      await tester.pump();
      expect(
        find.text('Ranked by effective cost (Pay Now minus cashback & points)'),
        findsOneWidget,
      );
      expect(find.text('Other Platforms (Best Effective First)'), findsOneWidget);

      // Unavailable rows expose inline Add / Fix link dialog with site validation
      final listScrollable = find.descendant(
        of: find.byType(ListView),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
      );
      final unavailHeader = find.text('Unavailable / No Offer');
      await tester.scrollUntilVisible(
        unavailHeader,
        300,
        scrollable: listScrollable.first,
      );
      await tester.pumpAndSettle();
      final addFixFinder = find.text('Add / Fix link');
      expect(addFixFinder, findsWidgets);
      await tester.ensureVisible(addFixFinder.first);
      await tester.tap(addFixFinder.first);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AlertDialog, 'Save & Compare'), findsOneWidget);
      expect(find.text('Add / Fix EazyDiner link'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, 'not a url');
      await tester.tap(find.text('Save & Compare'));
      await tester.pump();
      expect(find.text('Paste a valid restaurant link or app share text.'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField).last,
        'https://www.district.in/dining/ncr/sample-venue-123',
      );
      await tester.tap(find.text('Save & Compare'));
      await tester.pump();
      expect(find.text('That link is for District, not EazyDiner.'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    test('v1.0.9: custom restaurant unknowns, District fallback fee, UPI parser & fallback version', () {
      // Unknowns stay unknown in RestaurantRepository & Restaurant defaults
      final custom = RestaurantRepository.createCustomRestaurant(name: 'Mystery Cafe', area: 'CP');
      expect(custom.rating, equals(0.0));
      expect(custom.reviewsCount, equals(0));
      expect(custom.priceForTwo, equals(0.0));

      const plain = Restaurant(
        id: 'plain_1',
        name: 'Plain Spot',
        cuisine: 'Cafe',
        area: 'CP',
        city: 'Delhi',
        distanceKm: 1.0,
        rating: 0.0,
        priceForTwo: 0.0,
        platformOffers: {},
      );
      expect(plain.reviewsCount, equals(0));

      // District "payNow" fallback parses fee via FeeConfig.defaultWalkinFee
      const districtPayload = '{"allOffers":[],"bankOffers":[],"payNow":true}';
      final escaped = jsonEncode(districtPayload);
      final parsedDistrict = parseOffers(
        Site.district,
        '<script>self.__next_f.push([1,$escaped])</script>',
      );
      final walkinFallback = parsedDistrict.offers.where((o) => o.mode == Mode.walkin).single;
      expect(walkinFallback.fee, equals(FeeConfig.defaultWalkinFee(Site.district)));

      // UPI confirmation detail extraction
      final upi = PlatformWebViewScreen.parseUpiDetails(
        Uri.parse('upi://pay?pa=merchant@okaxis&pn=Castle%20BBQ&am=994.00&tn=Dining%20Bill'),
      );
      expect(upi.payeeVpa, equals('merchant@okaxis'));
      expect(upi.payeeName, equals('Castle BBQ'));
      expect(upi.amount, equals('994.00'));
      expect(upi.note, equals('Dining Bill'));

      // Updater fallback version matches pubspec.yaml 1.0.9+10
      expect(AppUpdateService.fallbackVersionName, equals('1.0.9'));
      expect(AppUpdateService.fallbackVersionCode, equals(10));
    });

    testWidgets('v1.0.9: SavedRestaurantsScreen refreshes rating, reviewsCount, and priceForTwo from cache', (tester) async {
      final stale = const Restaurant(
        id: 'saved_sync_1',
        name: 'Refresh Bistro',
        cuisine: 'Cafe',
        area: 'CP',
        city: 'New Delhi',
        distanceKm: 1.2,
        rating: 3.9,
        reviewsCount: 50,
        priceForTwo: 900.0,
        platformOffers: {},
      );
      final fresh = stale.copyWith(
        rating: 4.6,
        reviewsCount: 840,
        priceForTwo: 1450.0,
      );
      await SavedRestaurantsService.toggleSaved(stale);
      await RestaurantCacheService.saveCache('Connaught Place', [fresh]);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: SavedRestaurantsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Refresh Bistro'), findsOneWidget);
      expect(find.textContaining('4.6'), findsOneWidget);
      expect(find.textContaining('1450'), findsOneWidget);
    });

    test('disconnectPlatform invokes per-domain cookie clearing without wiping other platforms', () async {
      final calls = <MethodCall>[];
      const channel = MethodChannel('com.pricebite/share_receiver');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final offerService = OfferService();
      final s = await offerService.loadSettings();
      s.hasMagicPro = true;
      s.hasSwiggyOne = true;
      await offerService.saveSettings(s);

      await AccountStorageService.updateAccountLogin(
        platformKey: 'magicpin',
        isLoggedIn: true,
        userName: 'Tester',
        credits: 200,
      );
      await AccountStorageService.updateAccountLogin(
        platformKey: 'swiggy',
        isLoggedIn: true,
        userName: 'Tester',
        credits: 100,
      );

      // Disconnecting Magicpin while Swiggy stays connected -> scoped domains only, clearAllIfEmpty = false
      await PlatformSessionService.disconnectPlatform('magicpin');
      expect((await offerService.loadSettings()).hasMagicPro, isFalse);
      expect((await offerService.loadSettings()).hasSwiggyOne, isTrue);
      expect(calls.length, equals(1));
      expect(calls.first.method, equals('clearDomainCookies'));
      final args1 = Map<String, dynamic>.from(calls.first.arguments as Map);
      expect(args1['domains'], equals(['magicpin.in']));
      expect(args1['clearAllIfEmpty'], isFalse);

      // Disconnecting last connected platform (Swiggy) -> clearAllIfEmpty = true
      await PlatformSessionService.disconnectPlatform('swiggy');
      expect((await offerService.loadSettings()).hasSwiggyOne, isFalse);
      expect(calls.length, equals(2));
      final args2 = Map<String, dynamic>.from(calls.last.arguments as Map);
      expect(args2['domains'], equals(['swiggy.com']));
      expect(args2['clearAllIfEmpty'], isTrue);
    });
  });
}
