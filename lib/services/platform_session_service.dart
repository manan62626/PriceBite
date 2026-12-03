import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'account_storage_service.dart';
import 'offer_service.dart';

enum PlatformWebMode {
  connect,
  bookSeat,
  payBill,
}

class PlatformWebConfig {
  final String key;
  final String name;
  final String connectUrl;
  final String syncUrl;
  final String defaultUrl;
  final bool supportsWebPayBill;
  final bool supportsWebBookSeat;
  final bool supportsAutoCreditSync;
  final String creditSyncNote;
  final Color color;

  const PlatformWebConfig({
    required this.key,
    required this.name,
    required this.connectUrl,
    required this.syncUrl,
    required this.defaultUrl,
    required this.supportsWebPayBill,
    required this.supportsWebBookSeat,
    required this.supportsAutoCreditSync,
    required this.creditSyncNote,
    required this.color,
  });
}

class PlatformSyncSnapshot {
  final bool loggedIn;
  final String? userName;
  final double? credits;
  final String? membership;

  const PlatformSyncSnapshot({
    required this.loggedIn,
    this.userName,
    this.credits,
    this.membership,
  });
}

/// Manages official WebView platform sessions, domain-scoped disconnect markers,
/// URL routing for Book Seat vs Pay Bill, and privacy-preserving DOM credit/membership sync.
class PlatformSessionService {
  static const _pendingResetPrefix = 'pricebite_pending_webview_reset_';

  static const Map<String, PlatformWebConfig> configs = {
    'district': PlatformWebConfig(
      key: 'district',
      name: 'District',
      connectUrl: 'https://www.district.in/profile',
      syncUrl: 'https://www.district.in/profile',
      defaultUrl: 'https://www.district.in/dining',
      supportsWebPayBill: false,
      supportsWebBookSeat: true,
      supportsAutoCreditSync: false,
      creditSyncNote: 'District Credits can be updated manually after connecting.',
      color: Color(0xFF7B2CBF),
    ),
    'swiggy': PlatformWebConfig(
      key: 'swiggy',
      name: 'Swiggy Dineout',
      connectUrl: 'https://www.swiggy.com/auth',
      syncUrl: 'https://www.swiggy.com/my-account/super',
      defaultUrl: 'https://www.swiggy.com/dineout',
      supportsWebPayBill: false,
      supportsWebBookSeat: true,
      supportsAutoCreditSync: false,
      creditSyncNote: 'Swiggy One syncs on web; update DineCash manually.',
      color: Color(0xFFFC8019),
    ),
    'eazydiner': PlatformWebConfig(
      key: 'eazydiner',
      name: 'EazyDiner',
      connectUrl: 'https://www.eazydiner.com/account',
      syncUrl: 'https://www.eazydiner.com/account',
      defaultUrl: 'https://www.eazydiner.com',
      supportsWebPayBill: true,
      supportsWebBookSeat: true,
      supportsAutoCreditSync: true,
      creditSyncNote: 'Syncs EazyPoints & Prime status automatically.',
      color: Color(0xFFE23744),
    ),
    'magicpin': PlatformWebConfig(
      key: 'magicpin',
      name: 'Magicpin',
      connectUrl: 'https://magicpin.in/voucher/history/',
      syncUrl: 'https://magicpin.in/voucher/history/',
      defaultUrl: 'https://magicpin.in',
      supportsWebPayBill: false,
      supportsWebBookSeat: true,
      supportsAutoCreditSync: true,
      creditSyncNote: 'Syncs magicPoints automatically when signed in.',
      color: Color(0xFF9C27B0),
    ),
  };

  static const List<String> externalSchemes = [
    'upi',
    'tez',
    'gpay',
    'phonepe',
    'paytmmp',
    'bhim',
    'credpay',
    'intent',
    'tel',
    'mailto',
    'edition',
    'district',
    'zomato',
    'swiggydiners',
    'swiggy',
    'eazydiner',
    'magicpin',
  ];

  static String normalizeKey(String raw) {
    final lower = raw.toLowerCase();
    if (lower.contains('district') || lower.contains('zomato') || lower.contains('edition')) {
      return 'district';
    }
    if (lower.contains('swiggy') || lower.contains('dineout')) return 'swiggy';
    if (lower.contains('eazy') || lower.contains('diner')) return 'eazydiner';
    if (lower.contains('magic')) return 'magicpin';
    return lower;
  }

  static PlatformWebConfig? configFor(String key) => configs[normalizeKey(key)];

  static bool isExternalAppUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    return scheme.isNotEmpty && scheme != 'http' && scheme != 'https' && scheme != 'about' && scheme != 'blob' && scheme != 'data';
  }

  /// Resolves Android `intent://...#Intent;scheme=...;end` or regular custom scheme URI.
  static Uri? resolveExternalUri(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.startsWith('intent://')) {
      final schemeMatch = RegExp(r';scheme=([a-zA-Z0-9+.\-]+);').firstMatch(trimmed);
      final targetScheme = schemeMatch?.group(1);
      final bodyIdx = trimmed.indexOf('#Intent');
      final pathPart = bodyIdx != -1 ? trimmed.substring('intent://'.length, bodyIdx) : trimmed.substring('intent://'.length);
      if (targetScheme != null && targetScheme.isNotEmpty) {
        return Uri.tryParse('$targetScheme://$pathPart');
      }
      final fallbackMatch = RegExp(r'S\.browser_fallback_url=([^;]+);').firstMatch(trimmed);
      if (fallbackMatch != null) {
        return Uri.tryParse(Uri.decodeComponent(fallbackMatch.group(1)!));
      }
    }
    return Uri.tryParse(trimmed);
  }

  /// Builds safe official web URL for the requested action.
  static String resolveWebUrl({
    required String platformKey,
    required PlatformWebMode mode,
    String? restaurantWebUrl,
  }) {
    final cfg = configFor(platformKey);
    if (cfg == null) return restaurantWebUrl ?? 'https://www.google.com';

    if (mode == PlatformWebMode.connect) {
      return cfg.connectUrl;
    }

    final cleanRestUrl = (restaurantWebUrl ?? '').trim();
    if (cleanRestUrl.startsWith('http://') || cleanRestUrl.startsWith('https://')) {
      if (mode == PlatformWebMode.payBill && cfg.key == 'eazydiner') {
        // EazyDiner PayEazy supports direct payment checkout or restaurant PayEazy flow
        if (cleanRestUrl.contains('/restaurants/')) {
          return cleanRestUrl.replaceFirst('/restaurants/', '/payeazy-payment/');
        }
      }
      return cleanRestUrl;
    }
    return cfg.defaultUrl;
  }

  static Future<bool> consumePendingReset(String platformKey) async {
    final key = normalizeKey(platformKey);
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getBool('$_pendingResetPrefix$key') ?? false;
    if (pending) {
      await prefs.remove('$_pendingResetPrefix$key');
    }
    return pending;
  }

  /// Marks a single platform disconnected and schedules domain-scoped browser storage
  /// cleanup for only that platform so the other 3 platforms stay signed in.
  static Future<void> disconnectPlatform(String platformKey) async {
    final key = normalizeKey(platformKey);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('$_pendingResetPrefix$key', true);

    final accounts = await AccountStorageService.loadAccounts();
    final current = accounts[key];
    if (current != null) {
      accounts[key] = current.copyWith(
        isLoggedIn: false,
        userName: '',
        phoneNumber: '',
        membership: 'None',
        lastUpdated: DateTime.now(),
      );
      await AccountStorageService.saveAccounts(accounts);
    }

    final offerService = OfferService();
    final settings = await offerService.loadSettings();
    var changed = false;
    if (key == 'swiggy' && settings.hasSwiggyOne) {
      settings.hasSwiggyOne = false;
      changed = true;
    } else if (key == 'eazydiner' && settings.hasEazyDinerPrime) {
      settings.hasEazyDinerPrime = false;
      changed = true;
    }
    if (changed) {
      await offerService.saveSettings(settings);
    }
  }

  /// JavaScript run after official page load to clear ONLY the current domain's storage/cookies
  /// when re-connecting a previously disconnected platform.
  static const String domainStorageResetJs = '''
    (function() {
      try { window.localStorage && window.localStorage.clear(); } catch (_) {}
      try { window.sessionStorage && window.sessionStorage.clear(); } catch (_) {}
      try {
        var cookies = document.cookie.split(';');
        for (var i = 0; i < cookies.length; i++) {
          var name = cookies[i].split('=')[0].trim();
          if (!name) continue;
          document.cookie = name + '=;expires=Thu, 01 Jan 1970 00:00:00 GMT;path=/';
          document.cookie = name + '=;expires=Thu, 01 Jan 1970 00:00:00 GMT;path=/;domain=.' + location.hostname;
        }
      } catch (_) {}
      return true;
    })();
  ''';

  /// Privacy-safe JS inspection script extracting ONLY visible balance / membership / signed-in status.
  static String buildInspectionScript(String platformKey) {
    final key = normalizeKey(platformKey);
    switch (key) {
      case 'eazydiner':
        return r'''
          (function() {
            try {
              var text = (document.body && document.body.innerText) ? document.body.innerText : '';
              var url = location.href || '';
              var loginForm = /enter mobile|sign in|login\s*\/\s*sign up|verify otp/i.test(text) && !/eazypoints|my bookings|logout/i.test(text);
              var isAccountView = url.includes('/account') || /my bookings|eazypoints|logout/i.test(text);
              var ptsMatch = text.match(/(\d[\d,]*)\s*(?:EazyPoints|Eazy\s*Points|Points Balance)/i) || text.match(/(?:EazyPoints|Points Balance)\s*[:\-]?\s*(\d[\d,]*)/i);
              var pts = ptsMatch ? parseFloat(ptsMatch[1].replace(/,/g, '')) : null;
              var hasPrime = /eazydiner\s*prime\s*(?:member|active)|prime\s*active|valid\s*till/i.test(text) && !/join prime|upgrade to prime/i.test(text);
              return JSON.stringify({
                loggedIn: !loginForm && (isAccountView || pts !== null || hasPrime),
                credits: pts,
                membership: hasPrime ? 'EazyDiner Prime' : null
              });
            } catch (e) {
              return JSON.stringify({ loggedIn: false });
            }
          })();
        ''';
      case 'magicpin':
        return r'''
          (function() {
            try {
              var text = (document.body && document.body.innerText) ? document.body.innerText : '';
              var url = location.href || '';
              var loginPrompt = /login\s*\/\s*signup|enter your phone|verify mobile|sign in to magicpin/i.test(text) && !/logout|my vouchers|magicpoints/i.test(text);
              var ptsMatch = text.match(/(\d[\d,]*)\s*(?:magicPoints|magic\s*Points)/i) || text.match(/magicPoints\s*[:\-]?\s*(\d[\d,]*)/i);
              var pts = ptsMatch ? parseFloat(ptsMatch[1].replace(/,/g, '')) : null;
              var loggedIn = !loginPrompt && (pts !== null || /logout|voucher history/i.test(text) || (url.includes('/voucher/') && !loginPrompt));
              return JSON.stringify({
                loggedIn: loggedIn,
                credits: pts
              });
            } catch (e) {
              return JSON.stringify({ loggedIn: false });
            }
          })();
        ''';
      case 'swiggy':
        return r'''
          (function() {
            try {
              var text = (document.body && document.body.innerText) ? document.body.innerText : '';
              var url = location.href || '';
              var onAuth = url.includes('/auth') && /login|enter your phone|verify otp|one time password/i.test(text);
              var hasOne = /swiggy\s*one\s*(?:active|member|Savings|valid till)|you saved.*with swiggy one/i.test(text);
              var isProfile = url.includes('/my-account') && !onAuth && !/login\s*to\s*view/i.test(text);
              var signedIn = !onAuth && (isProfile || hasOne || /my account|logout|sign out/i.test(text));
              return JSON.stringify({
                loggedIn: signedIn,
                membership: hasOne ? 'Swiggy One' : null
              });
            } catch (e) {
              return JSON.stringify({ loggedIn: false });
            }
          })();
        ''';
      case 'district':
        return r'''
          (function() {
            try {
              var text = (document.body && document.body.innerText) ? document.body.innerText : '';
              var needsLogin = /login or sign up|enter phone number|verify otp|sign in to district/i.test(text) && !/my bookings|sign out|log out/i.test(text);
              var signedIn = !needsLogin && (/my bookings|profile|district pass|sign out|log out/i.test(text));
              return JSON.stringify({
                loggedIn: signedIn
              });
            } catch (e) {
              return JSON.stringify({ loggedIn: false });
            }
          })();
        ''';
      default:
        return 'JSON.stringify({ loggedIn: false })';
    }
  }

  static PlatformSyncSnapshot? parseInspectionResult(dynamic rawResult) {
    if (rawResult == null) return null;
    try {
      var str = rawResult.toString().trim();
      if (str.startsWith('"') && str.endsWith('"')) {
        str = jsonDecode(str).toString();
      }
      final map = jsonDecode(str) as Map<String, dynamic>;
      return PlatformSyncSnapshot(
        loggedIn: map['loggedIn'] == true,
        userName: map['userName']?.toString(),
        credits: (map['credits'] as num?)?.toDouble(),
        membership: map['membership']?.toString(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Applies inspected public account state (signed-in status, credits, One/Prime badge)
  /// to local AccountStorage + OfferService Settings.
  static Future<void> applySyncedSnapshot(
    String platformKey,
    PlatformSyncSnapshot snapshot, {
    bool forceConnected = false,
  }) async {
    final key = normalizeKey(platformKey);
    final accounts = await AccountStorageService.loadAccounts();
    final existing = accounts[key];
    if (existing == null) return;

    final markLoggedIn = forceConnected || snapshot.loggedIn;
    if (!markLoggedIn && !existing.isLoggedIn) return;

    await AccountStorageService.updateAccountLogin(
      platformKey: key,
      isLoggedIn: markLoggedIn,
      userName: (snapshot.userName != null && snapshot.userName!.trim().isNotEmpty)
          ? snapshot.userName!.trim()
          : (existing.userName.isNotEmpty ? existing.userName : 'Connected on this phone'),
      credits: snapshot.credits ?? existing.availableCredits,
      membership: snapshot.membership ?? (existing.membership == 'None' ? 'None' : existing.membership),
    );

    if (snapshot.membership != null) {
      final offerService = OfferService();
      final settings = await offerService.loadSettings();
      var changed = false;
      if (key == 'swiggy' && snapshot.membership == 'Swiggy One' && !settings.hasSwiggyOne) {
        settings.hasSwiggyOne = true;
        changed = true;
      } else if (key == 'eazydiner' &&
          snapshot.membership == 'EazyDiner Prime' &&
          !settings.hasEazyDinerPrime) {
        settings.hasEazyDinerPrime = true;
        changed = true;
      }
      if (changed) await offerService.saveSettings(settings);
    }
  }

  /// Returns `<connectedCount>` out of 4 official platform connections.
  static Future<int> getConnectedCount() async {
    final accounts = await AccountStorageService.loadAccounts();
    return accounts.values.where((a) => a.isLoggedIn).length;
  }
}
