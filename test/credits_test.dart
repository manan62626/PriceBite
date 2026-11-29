import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pricebite/core/models.dart';
import 'package:pricebite/services/account_storage_service.dart';
import 'package:pricebite/services/offer_service.dart';

void main() {
  setUp(() {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
  });

  test('Default accounts have 0 credits across all platforms', () async {
    final accounts = await AccountStorageService.loadAccounts();

    expect(accounts['magicpin']!.availableCredits, equals(0.0));
    expect(accounts['swiggy']!.availableCredits, equals(0.0));
    expect(accounts['eazydiner']!.availableCredits, equals(0.0));
    expect(accounts['district']!.availableCredits, equals(0.0));
  });

  test('When credits are 0, loadWallet returns 0 and getRankedQuotes applies 0 credits', () async {
    final offerService = OfferService();
    final wallet = await offerService.loadWallet();

    expect(wallet.available(Site.magicpin, DateTime.now()), equals(0.0));
    expect(wallet.available(Site.swiggy, DateTime.now()), equals(0.0));
    expect(wallet.available(Site.district, DateTime.now()), equals(0.0));
    expect(wallet.available(Site.eazydiner, DateTime.now()), equals(0.0));

    final quotes = await offerService.getRankedQuotes(
      restaurantId: 'test_rest_123',
      bill: 1500.0,
      mode: Mode.walkin,
      restaurantName: 'Test Bistro',
    );

    for (final q in quotes) {
      if (q.quote != null) {
        expect(q.quote!.credit, equals(0.0),
            reason: 'Platform ${q.quote!.site.name} must have 0 credits applied when balance is 0');
      }
    }
  });

  test('When user updates credits to 0, no credits are applied', () async {
    final offerService = OfferService();

    // Set credits to 0 explicitly
    await AccountStorageService.updateAccountCredits('magicpin', 0.0);
    await AccountStorageService.updateAccountCredits('swiggy', 0.0);

    final wallet = await offerService.loadWallet();
    expect(wallet.available(Site.magicpin, DateTime.now()), equals(0.0));
    expect(wallet.available(Site.swiggy, DateTime.now()), equals(0.0));

    final quotes = await offerService.getRankedQuotes(
      restaurantId: 'test_rest_456',
      bill: 1500.0,
      mode: Mode.walkin,
      restaurantName: 'Another Restaurant',
    );

    for (final q in quotes) {
      if (q.quote != null) {
        expect(q.quote!.credit, equals(0.0),
            reason: '${q.quote!.site.name} should have 0 credit applied');
      }
    }
  });

  test('Legacy mock balances are migrated to 0.0', () async {
    // Simulate legacy v2 SharedPreferences having 150 for magicpin and 250 for swiggy
    SharedPreferences.setMockInitialValues({
      'pricebite_connected_accounts_v2': '''{
        "magicpin": {"platformKey":"magicpin","displayName":"Magicpin","isLoggedIn":true,"userName":"Manan","phoneNumber":"","availableCredits":150.0,"creditName":"Magicredits","membership":"Magicpin Pro","savedCards":[],"lastUpdated":"2026-11-20T10:00:00.000"},
        "swiggy": {"platformKey":"swiggy","displayName":"Swiggy Dineout","isLoggedIn":true,"userName":"Manan","phoneNumber":"","availableCredits":250.0,"creditName":"Swiggy Dinecash","membership":"Swiggy One","savedCards":[],"lastUpdated":"2026-11-20T10:00:00.000"}
      }''',
      'wallet_v1': '[{"id":"magicpin_legacy","site":"magicpin","amount":150.0,"note":""}]',
    });

    final accounts = await AccountStorageService.loadAccounts();
    expect(accounts['magicpin']!.availableCredits, equals(0.0));
    expect(accounts['swiggy']!.availableCredits, equals(0.0));

    final offerService = OfferService();
    final wallet = await offerService.loadWallet();
    expect(wallet.available(Site.magicpin, DateTime.now()), equals(0.0));
  });
}
