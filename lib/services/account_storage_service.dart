import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/connected_accounts.dart';

class AccountStorageService {
  static const String _accountsKey = 'pricebite_connected_accounts_v3';
  static const String _accountsLegacyKey = 'pricebite_connected_accounts_v2';
  static const String _migratedV2CreditsKey = 'pricebite_migrated_v2_credits_done';
  static const String _bankCardsKey = 'pricebite_saved_bank_cards_v2';
  static const String _walletsKey = 'pricebite_saved_wallets_v1';

  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// Common Indian banking & dining cards offered during explicit card onboarding.
  static const List<String> popularIndianCards = [
    'HDFC Swiggy Credit Card',
    'HDFC Regalia Gold',
    'IndusInd EazyDiner Card',
    'ICICI Sapphiro / Coral',
    'Axis Bank Atlas / Magnus',
    'SBI Cashback Card',
    'Kotak White / Zen',
  ];

  /// Common Indian digital wallets & payment apps supported across dining platforms.
  static const List<String> popularIndianWallets = [
    'Paytm',
    'MobiKwik',
    'Amazon Pay',
    'PhonePe',
    'CRED Pay',
    'LazyPay',
    'Simpl',
    'Freecharge',
    'Navi UPI',
  ];

  static Future<Map<String, PlatformAccount>> loadAccounts() async {
    final prefs = await SharedPreferences.getInstance();
    var jsonStr = prefs.getString(_accountsKey);

    // One-time migration from v2 -> v3 clearing legacy mock seed balances cleanly
    final alreadyMigrated = prefs.getBool(_migratedV2CreditsKey) ?? false;
    if (jsonStr == null && !alreadyMigrated) {
      final legacyStr = prefs.getString(_accountsLegacyKey);
      if (legacyStr != null) {
        try {
          final Map<String, dynamic> decoded = jsonDecode(legacyStr);
          final result = <String, PlatformAccount>{};
          decoded.forEach((key, val) {
            final acc = PlatformAccount.fromJson(val as Map<String, dynamic>);
            final cleanCredits = (acc.availableCredits == 100.0 ||
                    acc.availableCredits == 250.0 ||
                    acc.availableCredits == 350.0 ||
                    acc.availableCredits == 150.0)
                ? 0.0
                : acc.availableCredits;
            result[key] = acc.copyWith(availableCredits: cleanCredits);
          });
          _ensureAllPlatforms(result);
          await prefs.setBool(_migratedV2CreditsKey, true);
          await saveAccounts(result);
          return result;
        } catch (_) {}
      }
      await prefs.setBool(_migratedV2CreditsKey, true);
    }

    if (jsonStr != null) {
      try {
        final Map<String, dynamic> decoded = jsonDecode(jsonStr);
        final result = <String, PlatformAccount>{};
        decoded.forEach((key, val) {
          result[key] = PlatformAccount.fromJson(val as Map<String, dynamic>);
        });
        _ensureAllPlatforms(result);
        return result;
      } catch (_) {}
    }

    final defaults = <String, PlatformAccount>{};
    _ensureAllPlatforms(defaults);
    await saveAccounts(defaults);
    return defaults;
  }

  static void _ensureAllPlatforms(Map<String, PlatformAccount> result) {
    result.putIfAbsent('district', PlatformAccount.defaultDistrict);
    result.putIfAbsent('swiggy', PlatformAccount.defaultSwiggy);
    result.putIfAbsent('eazydiner', PlatformAccount.defaultEazyDiner);
    result.putIfAbsent('magicpin', PlatformAccount.defaultMagicpin);
  }

  static Future<void> saveAccounts(Map<String, PlatformAccount> accounts) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(
      accounts.map((key, value) => MapEntry(key, value.toJson())),
    );
    await prefs.setString(_accountsKey, encoded);
    changes.value++;
  }

  static Future<void> updateAccountCredits(
      String platformKey, double newCredits) async {
    final accounts = await loadAccounts();
    if (accounts.containsKey(platformKey)) {
      accounts[platformKey] = accounts[platformKey]!.copyWith(
        availableCredits: newCredits,
        lastUpdated: DateTime.now(),
      );
      await saveAccounts(accounts);
    }
  }

  static Future<void> updateAccountLogin({
    required String platformKey,
    required bool isLoggedIn,
    String? userName,
    String? phone,
    double? credits,
    String? membership,
  }) async {
    final accounts = await loadAccounts();
    if (accounts.containsKey(platformKey)) {
      accounts[platformKey] = accounts[platformKey]!.copyWith(
        isLoggedIn: isLoggedIn,
        userName: userName,
        phoneNumber: phone,
        availableCredits: credits,
        membership: membership,
        lastUpdated: DateTime.now(),
      );
      await saveAccounts(accounts);
    }
  }

  static Future<List<String>> loadUserBankCards() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_bankCardsKey) ?? <String>[];
  }

  static Future<void> saveUserBankCards(List<String> cards) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_bankCardsKey, cards);
    changes.value++;
  }

  static Future<List<String>> loadUserWallets() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_walletsKey) ?? <String>[];
  }

  static Future<void> saveUserWallets(List<String> wallets) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_walletsKey, wallets);
    changes.value++;
  }
}
