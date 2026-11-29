import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/connected_accounts.dart';

class AccountStorageService {
  static const String _accountsKey = 'pricebite_connected_accounts_v3';
  static const String _accountsLegacyKey = 'pricebite_connected_accounts_v2';
  static const String _bankCardsKey = 'pricebite_saved_bank_cards_v2';

  static Future<Map<String, PlatformAccount>> loadAccounts() async {
    final prefs = await SharedPreferences.getInstance();
    var jsonStr = prefs.getString(_accountsKey);

    // If v3 doesn't exist yet, check legacy v2 and migrate
    if (jsonStr == null) {
      final legacyStr = prefs.getString(_accountsLegacyKey);
      if (legacyStr != null) {
        try {
          final Map<String, dynamic> decoded = jsonDecode(legacyStr);
          final result = <String, PlatformAccount>{};
          decoded.forEach((key, val) {
            final acc = PlatformAccount.fromJson(val as Map<String, dynamic>);
            // Clear out legacy mock default credit balances (100, 250, 350, 150)
            final cleanCredits = (acc.availableCredits == 100.0 ||
                    acc.availableCredits == 250.0 ||
                    acc.availableCredits == 350.0 ||
                    acc.availableCredits == 150.0)
                ? 0.0
                : acc.availableCredits;
            result[key] = acc.copyWith(availableCredits: cleanCredits);
          });
          if (!result.containsKey('district')) {
            result['district'] = PlatformAccount.defaultDistrict();
          }
          if (!result.containsKey('swiggy')) {
            result['swiggy'] = PlatformAccount.defaultSwiggy();
          }
          if (!result.containsKey('eazydiner')) {
            result['eazydiner'] = PlatformAccount.defaultEazyDiner();
          }
          if (!result.containsKey('magicpin')) {
            result['magicpin'] = PlatformAccount.defaultMagicpin();
          }
          await saveAccounts(result);
          return result;
        } catch (_) {}
      }
    }

    if (jsonStr != null) {
      try {
        final Map<String, dynamic> decoded = jsonDecode(jsonStr);
        final result = <String, PlatformAccount>{};
        decoded.forEach((key, val) {
          result[key] = PlatformAccount.fromJson(val as Map<String, dynamic>);
        });
        // Ensure all 4 platforms exist
        if (!result.containsKey('district')) {
          result['district'] = PlatformAccount.defaultDistrict();
        }
        if (!result.containsKey('swiggy')) {
          result['swiggy'] = PlatformAccount.defaultSwiggy();
        }
        if (!result.containsKey('eazydiner')) {
          result['eazydiner'] = PlatformAccount.defaultEazyDiner();
        }
        if (!result.containsKey('magicpin')) {
          result['magicpin'] = PlatformAccount.defaultMagicpin();
        }
        return result;
      } catch (_) {
        // Fall back to defaults
      }
    }

    // Default pre-seeded state with 0 credits
    final defaults = {
      'district': PlatformAccount.defaultDistrict(),
      'swiggy': PlatformAccount.defaultSwiggy(),
      'eazydiner': PlatformAccount.defaultEazyDiner(),
      'magicpin': PlatformAccount.defaultMagicpin(),
    };
    await saveAccounts(defaults);
    return defaults;
  }

  static Future<void> saveAccounts(Map<String, PlatformAccount> accounts) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(
      accounts.map((key, value) => MapEntry(key, value.toJson())),
    );
    await prefs.setString(_accountsKey, encoded);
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
    final list = prefs.getStringList(_bankCardsKey);
    if (list != null && list.isNotEmpty) {
      return list;
    }
    final defaultCards = [
      'HDFC Swiggy Credit Card',
      'HDFC Regalia Gold',
      'IndusInd EazyDiner Card',
      'ICICI Sapphiro / Coral',
      'Axis Bank Atlas / Magnus',
      'SBI Cashback Card',
    ];
    await prefs.setStringList(_bankCardsKey, defaultCards);
    return defaultCards;
  }

  static Future<void> saveUserBankCards(List<String> cards) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_bankCardsKey, cards);
  }
}
