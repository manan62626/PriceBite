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

class PlatformWebOutcome {
  final bool connected;
  final bool confirmedTransaction;
  final bool launchedNativeApp;
  final double? creditsBefore;
  final double? creditsAfter;
  final String? membership;

  const PlatformWebOutcome({
    this.connected = false,
    this.confirmedTransaction = false,
    this.launchedNativeApp = false,
    this.creditsBefore,
    this.creditsAfter,
    this.membership,
  });

  bool get creditsChanged =>
      creditsBefore != null &&
      creditsAfter != null &&
      (creditsAfter! - creditsBefore!).abs() >= 1.0;
}

class WebVenueLiveState {
  final String platformKey;
  final bool loaded;
  final bool hasPayBill;
  final bool hasBookSeat;
  final bool isUnavailable;
  final String? unavailableReason;
  final double? walkinPercent;
  final double? bookingPercent;
  final double? convenienceFee;
  final double? coverCharge;
  final bool? feePerGuest;
  final double? walkinCap;
  final double? bookingCap;
  final double? walkinMinBill;
  final double? bookingMinBill;
  final double? cashbackPercent;
  final bool creditsAllowed;
  final double? maxRedeemableCredits;
  final double? maxCreditPercent;
  final List<String> bankOfferTexts;
  final List<Map<String, dynamic>> structuredBankOffers;
  final List<String> bookingSlotHints;
  final String? headlineOffer;
  final bool? primeEligible;
  final bool? feeAdjustedAgainstBill;
  final double? exactPayableTotal;
  final double? exactDiscountAmount;
  final double? exactFeeAmount;
  final bool retrievedFromPaymentPage;
  final bool paymentPageUnavailable;
  final List<String> availableSlots;

  const WebVenueLiveState({
    required this.platformKey,
    this.loaded = false,
    this.hasPayBill = false,
    this.hasBookSeat = false,
    this.isUnavailable = false,
    this.unavailableReason,
    this.walkinPercent,
    this.bookingPercent,
    this.convenienceFee,
    this.coverCharge,
    this.feePerGuest,
    this.walkinCap,
    this.bookingCap,
    this.walkinMinBill,
    this.bookingMinBill,
    this.cashbackPercent,
    this.creditsAllowed = false,
    this.maxRedeemableCredits,
    this.maxCreditPercent,
    this.bankOfferTexts = const [],
    this.structuredBankOffers = const [],
    this.bookingSlotHints = const [],
    this.headlineOffer,
    this.primeEligible,
    this.feeAdjustedAgainstBill,
    this.exactPayableTotal,
    this.exactDiscountAmount,
    this.exactFeeAmount,
    this.retrievedFromPaymentPage = false,
    this.paymentPageUnavailable = false,
    this.availableSlots = const [],
  });
}

/// Manages official WebView platform sessions, domain-scoped disconnect markers,
/// URL routing for Book Seats & Pay Bill, auto-credit/membership sync, and
/// live background venue availability & fee extraction.
class PlatformSessionService {
  static const _pendingResetPrefix = 'pricebite_pending_webview_reset_';
  static const String mobileUserAgent =
      'Mozilla/5.0 (Linux; Android 13; SM-G998B) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  static const Map<String, PlatformWebConfig> configs = {
    'district': PlatformWebConfig(
      key: 'district',
      name: 'District',
      connectUrl: 'https://www.district.in/profile',
      syncUrl: 'https://www.district.in/profile',
      defaultUrl: 'https://www.district.in/dining',
      supportsWebPayBill: true,
      supportsWebBookSeat: true,
      supportsAutoCreditSync: false,
      creditSyncNote: 'Auto-checks session; District Credits are app-wallet only.',
      color: Color(0xFF7B2CBF),
    ),
    'swiggy': PlatformWebConfig(
      key: 'swiggy',
      name: 'Swiggy Dineout',
      connectUrl: 'https://www.swiggy.com/auth',
      syncUrl: 'https://www.swiggy.com/my-account/super',
      defaultUrl: 'https://www.swiggy.com/dineout',
      supportsWebPayBill: true,
      supportsWebBookSeat: true,
      supportsAutoCreditSync: true,
      creditSyncNote: 'Auto-syncs Swiggy One status & visible DineCash/Money balance.',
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
      creditSyncNote: 'Auto-syncs EazyPoints & Prime status.',
      color: Color(0xFFE23744),
    ),
    'magicpin': PlatformWebConfig(
      key: 'magicpin',
      name: 'Magicpin',
      connectUrl: 'https://magicpin.in/voucher/history/',
      syncUrl: 'https://magicpin.in/voucher/history/',
      defaultUrl: 'https://magicpin.in',
      supportsWebPayBill: true,
      supportsWebBookSeat: true,
      supportsAutoCreditSync: true,
      creditSyncNote: 'Auto-syncs magicPoints balance when signed in.',
      color: Color(0xFF9C27B0),
    ),
  };

  static const List<String> paymentOrDialerSchemes = [
    'upi',
    'tez',
    'gpay',
    'phonepe',
    'paytm',
    'paytmmp',
    'bhim',
    'credpay',
    'amazonpay',
    'mobikwik',
    'freecharge',
    'slice',
    'juspay',
    'whatsapp',
    'tel',
    'mailto',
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

  static bool isStoreOrPromoUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    if (scheme == 'market') return true;
    return host.contains('play.google.com') ||
        host.contains('apps.apple.com') ||
        host.contains('itunes.apple.com') ||
        host.contains('click.swiggy.com') ||
        host.contains('swiggy.app.link') ||
        host.contains('edition.app.link') ||
        host.contains('magicpin.app.link') ||
        host.contains('onelink.me');
  }

  static bool isPlatformAppScheme(String scheme) {
    switch (scheme.toLowerCase()) {
      case 'edition':
      case 'district':
      case 'zomato':
      case 'swiggy':
      case 'swiggydiners':
      case 'eazydiner':
      case 'magicpin':
        return true;
      default:
        return false;
    }
  }

  /// Returns true ONLY for payment/UPI/dialer intents that genuinely should hand off outside WebView.
  static bool isPaymentOrDialerUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (paymentOrDialerSchemes.contains(scheme)) return true;
    if (scheme == 'intent') {
      final raw = uri.toString().toLowerCase();
      return paymentOrDialerSchemes.any(
        (s) => raw.contains('scheme=$s') || raw.contains('$s://'),
      );
    }
    return false;
  }

  /// Blocks smart-app / Play Store / native app redirects in background & login views so WebView
  /// never bounces out of PriceBite to Play Store or partner app upsell links unexpectedly.
  static bool isBlockedAppHijackUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (isStoreOrPromoUri(uri)) return true;
    if (isPlatformAppScheme(scheme)) {
      return true;
    }
    if (scheme == 'intent' && !isPaymentOrDialerUri(uri)) {
      return true;
    }
    return false;
  }

  /// Extracts a user-triggered native app handoff URI string during Pay Bill / Book Seats flows,
  /// preserving exact host case (e.g. `magicpin://walletRecharge?merchantId=...` for Android
  /// case-sensitive IntentFilter host matching) while blocking Play Store / ad trackers.
  static String? resolveUserTriggeredAppUrl(Uri uri) {
    if (isStoreOrPromoUri(uri)) return null;
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();

    if (host.endsWith('magicpin.in') &&
        uri.path.replaceAll(RegExp(r'/+$'), '') == '/app') {
      final rawAction = (uri.queryParameters['action'] ?? '').trim().replaceAll(RegExp(r'^/+|/+$'), '');
      final lowerAction = rawAction.toLowerCase();
      final merchantUserId = (uri.queryParameters['merchantUserId'] ??
              uri.queryParameters['merchantId'] ??
              uri.queryParameters['userId'] ??
              '')
          .trim();
      if ((lowerAction == 'walletrecharge' || lowerAction == 'paybill' || lowerAction == 'paydeal') &&
          merchantUserId.isNotEmpty) {
        return 'magicpin://paydeal?merchantUserId=${Uri.encodeQueryComponent(merchantUserId)}';
      }
      if (lowerAction == 'booking' && merchantUserId.isNotEmpty) {
        return 'magicpin://profilemerchant?userId=${Uri.encodeQueryComponent(merchantUserId)}';
      }
      final filteredParams = Map<String, String>.from(uri.queryParameters)
        ..remove('action')
        ..remove('wfb')
        ..remove('app_redirect')
        ..remove('journey_id');
      final actionName = rawAction.isEmpty ? 'launchapp' : rawAction;
      final query = Uri(queryParameters: filteredParams.isEmpty ? null : filteredParams).query;
      return query.isEmpty ? 'magicpin://$actionName' : 'magicpin://$actionName?$query';
    }

    if (scheme == 'magicpin') {
      final lowerHost = uri.host.toLowerCase();
      if ((lowerHost == 'walletrecharge' || lowerHost == 'paybill') &&
          uri.queryParameters.isNotEmpty) {
        final merchantUserId = (uri.queryParameters['merchantUserId'] ??
                uri.queryParameters['merchantId'] ??
                uri.queryParameters['userId'] ??
                '')
            .trim();
        if (merchantUserId.isNotEmpty) {
          return 'magicpin://paydeal?merchantUserId=${Uri.encodeQueryComponent(merchantUserId)}';
        }
      }
      if (lowerHost == 'booking') {
        final merchantUserId = (uri.queryParameters['merchantUserId'] ??
                uri.queryParameters['merchantId'] ??
                uri.queryParameters['userId'] ??
                '')
            .trim();
        if (merchantUserId.isNotEmpty) {
          return 'magicpin://profilemerchant?userId=${Uri.encodeQueryComponent(merchantUserId)}';
        }
      }
      return uri.toString();
    }

    if (isPlatformAppScheme(scheme)) {
      return uri.toString();
    }

    if (scheme == 'intent' && !isPaymentOrDialerUri(uri)) {
      final raw = uri.toString();
      if (isStoreOrPromoUri(resolveExternalUri(raw) ?? uri)) return null;
      return raw;
    }
    return null;
  }

  /// Extracts a parsed [Uri] variant of [resolveUserTriggeredAppUrl].
  static Uri? resolveUserTriggeredAppUri(Uri uri) {
    final raw = resolveUserTriggeredAppUrl(uri);
    if (raw == null) return null;
    return raw.startsWith('intent://') ? resolveExternalUri(raw) : Uri.tryParse(raw);
  }

  /// Best-effort JS helper that prefills the user's bill amount (`billAmount`) inside
  /// supported Pay Bill checkout sheets (Magicpin MagicPay drawer, EazyDiner PayEazy, etc.)
  /// once per page URL so users don't have to re-type ₹1500 manually.
  static String buildBillPrefillScript(
    String platformKey,
    double billAmount, {
    bool allowAutoClick = true,
  }) {
    final key = normalizeKey(platformKey);
    final amountInt = billAmount.round();
    if (amountInt <= 0) return '';
    return '''
      (function() {
        var key = '${key.replaceAll("'", "")}';
        var amt = '$amountInt';
        var allowAutoClick = ${allowAutoClick ? 'true' : 'false'};
        var curUrl = location.href;
        if (window.__pbPrefilledDoneUrl === curUrl) return;
'''
        r'''
        try {
          var setReactInput = function(el, val) {
            if (!el) return false;
            try { el.focus(); } catch (_) {}
            try { if (el._valueTracker) el._valueTracker.setValue(''); } catch (_) {}
            var desc = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
            if (desc && desc.set) desc.set.call(el, val);
            else el.value = val;
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
            return true;
          };

          var findAmountInput = function() {
            var list = document.querySelectorAll(
              'input.enter-amount, input[placeholder*="amount" i], input[placeholder*="bill" i], input[inputmode="decimal"], input[inputmode="numeric"], input[type="tel"], input[type="number"], input[type="text"]'
            );
            for (var j = 0; j < list.length; j++) {
              var c = list[j];
              var meta = (c.getAttribute('placeholder') || '') + ' ' + (c.getAttribute('aria-label') || '') + ' ' + (c.name || '') + ' ' + (c.id || '');
              if (/search|location|city|coupon|code|phone|mobile|otp|email|name|guest/i.test(meta)) continue;
              var rect = c.getBoundingClientRect ? c.getBoundingClientRect() : null;
              if (rect && rect.width > 0 && rect.height > 0) return c;
            }
            return null;
          };

          var tryFillAmount = function() {
            var inp = findAmountInput();
            if (!inp) return false;
            var cur = String(inp.value || '').replace(/[^0-9.]/g, '');
            if (!cur || cur === '0') {
              setReactInput(inp, amt);
            }
            window.__pbPrefilledDoneUrl = location.href;
            return true;
          };

          var tryOpenAndPrefill = function(btnRegex) {
            if (tryFillAmount()) return;
            if (!window.__pbClickedPayBillForUrl || window.__pbClickedPayBillForUrl !== location.href) {
              var els = document.querySelectorAll('button, a, [role="button"]');
              for (var i = 0; i < els.length; i++) {
                var txt = (els[i].innerText || '').replace(/\s+/g, ' ').trim();
                if (btnRegex.test(txt) && txt.length < 120) {
                  window.__pbClickedPayBillForUrl = location.href;
                  els[i].click();
                  break;
                }
              }
            }
            setTimeout(tryFillAmount, 350);
            setTimeout(tryFillAmount, 800);
            setTimeout(tryFillAmount, 1500);
          };

          if (key === 'magicpin' || key === 'swiggy') {
            var btnRe = /^enter\s+total\s+bill\s+amount|^pay\s*bill\b|^pay\s+your\s+bill|^e-?pay\b/i;
            if (allowAutoClick) {
              tryOpenAndPrefill(btnRe);
              setTimeout(function() { tryOpenAndPrefill(btnRe); }, 600);
              setTimeout(function() { tryOpenAndPrefill(btnRe); }, 1400);
            } else {
              if (!tryFillAmount()) setTimeout(tryFillAmount, 500);
            }
            setTimeout(tryFillAmount, 2200);
          } else if (key === 'eazydiner') {
            if (!tryFillAmount()) setTimeout(tryFillAmount, 600);
          }
        } catch (_) {}
      })();
    ''';
  }

  static bool isExternalAppUri(Uri uri) => isPaymentOrDialerUri(uri);

  /// Resolves Android `intent://...#Intent;scheme=...;end` or regular custom scheme URI.
  static Uri? resolveExternalUri(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.startsWith('intent://')) {
      final schemeMatch = RegExp(r'(?:;|#Intent;)scheme=([a-zA-Z0-9+.\-]+)').firstMatch(trimmed);
      final targetScheme = schemeMatch?.group(1);
      final bodyIdx = trimmed.indexOf('#Intent');
      final pathPart = bodyIdx != -1
          ? trimmed.substring('intent://'.length, bodyIdx)
          : trimmed.substring('intent://'.length);
      if (targetScheme != null && targetScheme.isNotEmpty) {
        return Uri.tryParse('$targetScheme://$pathPart');
      }
      final fallback = extractIntentFallbackUri(trimmed);
      if (fallback != null) return fallback;
    }
    return Uri.tryParse(trimmed);
  }

  /// Extracts `S.browser_fallback_url` from an Android `intent://` URI when non-store.
  static Uri? extractIntentFallbackUri(String rawUrl) {
    final fallbackMatch = RegExp(r'S\.browser_fallback_url=([^;]+)').firstMatch(rawUrl);
    if (fallbackMatch == null) return null;
    try {
      final decoded = Uri.decodeComponent(fallbackMatch.group(1)!);
      final uri = Uri.tryParse(decoded);
      if (uri != null && !isStoreOrPromoUri(uri)) {
        return uri;
      }
    } catch (_) {}
    return null;
  }

  /// Builds official in-app web URL for Connect, Book Seats, or Pay Bill across all 4 platforms.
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
        final uri = Uri.tryParse(cleanRestUrl);
        if (uri != null && uri.host.toLowerCase().contains('eazydiner.com')) {
          final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
          if (segs.isNotEmpty && segs.first == 'payeazy-payment') {
            return cleanRestUrl;
          }
          // Official route is https://www.eazydiner.com/payeazy-payment/<city>/<slug>
          if (segs.length >= 3 && segs[1] == 'restaurants') {
            return 'https://${uri.host}/payeazy-payment/${segs[0]}/${segs[2]}';
          }
          const excluded = {'deals', 'restaurants', 'search', 'user', 'prime', 'payeazy'};
          if (segs.length == 2 &&
              !excluded.contains(segs[0].toLowerCase()) &&
              !excluded.contains(segs[1].toLowerCase())) {
            return 'https://${uri.host}/payeazy-payment/${segs[0]}/${segs[1]}';
          }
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

  /// Marks a single platform disconnected and schedules domain-scoped storage reset.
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

  /// Hides intrusive sticky "Open in App" banners inside mobile webviews cleanly.
  static const String hideAppUpsellBannerJs = r'''
    (function() {
      try {
        var els = document.querySelectorAll('div,section,header,a,button');
        for (var i = 0; i < els.length; i++) {
          var t = (els[i].innerText || '').trim();
          if (/^open\s+in\s+app\b|^open\s+app$/i.test(t) ||
              (/open\s+in\s+app\s+for\s+better/i.test(t) && els[i].innerText.length < 120)) {
            var p = els[i].closest('div[style*="fixed"],div[class*="banner"],header') || els[i].parentElement;
            if (p && p.innerText && p.innerText.length < 180) {
              p.style.display = 'none';
            }
          }
        }
      } catch (_) {}
    })();
  ''';

  /// Privacy-safe JS inspection script extracting ONLY signed-in status, balance, and membership.
  static String buildInspectionScript(String platformKey) {
    final key = normalizeKey(platformKey);
    switch (key) {
      case 'eazydiner':
        return r'''
          (function() {
            try {
              var text = (document.body && document.body.innerText) ? document.body.innerText : '';
              var url = location.href || '';
              var loginForm = /enter mobile|sign in|login\s*\/\s*sign up|verify otp|continue with phone/i.test(text) && !/eazypoints|my bookings|logout/i.test(text);
              var isAccountView = (url.includes('/account') && !loginForm) || /my bookings|eazypoints|logout/i.test(text);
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
              var loginPrompt = /login\s*\/\s*signup|enter your phone|verify mobile|sign in to magicpin/i.test(text) && !/you have|lifetime savings|logout|my vouchers/i.test(text);
              var ptsMatch = text.match(/You\s+Have\s*\+?\s*(\d[\d,]*)/i) ||
                             text.match(/(\d[\d,]*)\s*(?:magicPoints|magic\s*Points|coins)/i) ||
                             text.match(/magicPoints\s*[:\-]?\s*(\d[\d,]*)/i);
              var pts = ptsMatch ? parseFloat(ptsMatch[1].replace(/,/g, '')) : null;
              if (pts === null) {
                var nodes = document.querySelectorAll('header a, header button, header div, nav div');
                for (var i = 0; i < nodes.length; i++) {
                  var nt = (nodes[i].innerText || '').trim();
                  if (/^\d{1,6}$/.test(nt) && nodes[i].querySelector('img,svg')) {
                    pts = parseFloat(nt);
                    break;
                  }
                }
              }
              var loggedIn = !loginPrompt && (pts !== null || /you\s+have|lifetime savings|logout|voucher history/i.test(text));
              var isPro = /magicpro\s*(?:active|member)|you\s+are\s+a\s+pro/i.test(text) && !/upgrade to magicpro|unlock.*magicpro/i.test(text);
              return JSON.stringify({
                loggedIn: loggedIn,
                credits: pts,
                membership: isPro ? 'magicPro' : null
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
              var onAuth = url.includes('/auth') && /login|enter phone|enter your phone|verify otp|one time password|create an account/i.test(text);
              var hasSignInBtn = false;
              var btns = document.querySelectorAll('a,button,span');
              for (var i = 0; i < btns.length; i++) {
                var bt = (btns[i].innerText || '').trim();
                if (/^sign\s*in$/i.test(bt)) { hasSignInBtn = true; break; }
              }
              var hasAccountLink = !!document.querySelector('a[href*="/my-account"]');
              var hasAddressHome = /food delivery|instamart|dineout/i.test(text) && !hasSignInBtn && !onAuth;
              var hasOne = /swiggy\s*one\s*(?:active|member|savings|valid till|benefits)|you saved.*with swiggy one/i.test(text) && !/buy swiggy one|join swiggy one/i.test(text);
              var dcMatch = text.match(/(?:DineCash|Swiggy Money|Available Balance|Wallet Balance)\s*[:\-]?\s*₹?\s*(\d[\d,]*)/i);
              var credits = dcMatch ? parseFloat(dcMatch[1].replace(/,/g, '')) : null;
              var isProfile = url.includes('/my-account') && !onAuth && !/login\s*to\s*view/i.test(text);
              var signedIn = !onAuth && !hasSignInBtn && (isProfile || hasAccountLink || hasOne || hasAddressHome || /my account|logout|sign out/i.test(text));
              return JSON.stringify({
                loggedIn: signedIn,
                credits: credits,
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
              var needsLogin = /(?:login or sign up|enter phone number|verify otp|sign in to district|continue with mobile)/i.test(text) && !/view bookings|log\s*out|sign\s*out/i.test(text);
              var signedIn = !needsLogin && (/view bookings|review your bookings|my bookings|district pass|sign\s*out|log\s*out/i.test(text) || /\+91\s*\d{10}/.test(text));
              var passActive = /district pass\s*(?:active|valid)/i.test(text);
              var crMatch = text.match(/(?:District\s*(?:Credits|Cash)|Credits Balance)\s*[:\-]?\s*₹?\s*(\d[\d,]*)/i);
              var credits = crMatch ? parseFloat(crMatch[1].replace(/,/g, '')) : null;
              return JSON.stringify({
                loggedIn: signedIn,
                credits: credits,
                membership: passActive ? 'District Pass' : null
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

  /// Navigates into a platform's live Pre-book date & meal-slot view (e.g. District `/book`)
  /// so background verification reads tomorrow's/selected date's real slot availability & cover charges.
  static String buildBookingNavigateScript(
    String platformKey, {
    required String targetDateIso,
    required int guests,
    required String targetSlot,
  }) {
    final key = normalizeKey(platformKey);
    return '''
      (function() {
        var key = '${key.replaceAll("'", "")}';
        var targetDateIso = '${targetDateIso.replaceAll("'", "")}';
        var targetGuests = $guests;
        var targetSlot = '${targetSlot.replaceAll("'", "")}'.toLowerCase();
'''
        r'''
        try {
          var pressEl = function(el) {
            if (!el) return;
            try { el.scrollIntoView && el.scrollIntoView({ block: 'center', behavior: 'instant' }); } catch (_) {}
            var opts = { bubbles: true, cancelable: true, view: window, button: 0 };
            try { el.dispatchEvent(new PointerEvent('pointerdown', Object.assign({ pointerId: 1, pointerType: 'touch', isPrimary: true }, opts))); } catch (_) {}
            try { el.dispatchEvent(new MouseEvent('mousedown', opts)); } catch (_) {}
            try { el.focus && el.focus(); } catch (_) {}
            try { el.dispatchEvent(new PointerEvent('pointerup', Object.assign({ pointerId: 1, pointerType: 'touch', isPrimary: true }, opts))); } catch (_) {}
            try { el.dispatchEvent(new MouseEvent('mouseup', opts)); } catch (_) {}
            try { el.click(); } catch (_) {}
          };

          if (key === 'district') {
            var findDateTrigger = function() {
              var triggers = document.querySelectorAll('button[aria-haspopup="menu"], button[aria-label="Dropdown"]');
              var dateHintRe = /\b(?:today|tomorrow|mon|tue|wed|thu|fri|sat|sun)\b|\d{1,2}\s*(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\b/i;
              for (var ti = 0; ti < triggers.length; ti++) {
                var txt = (triggers[ti].innerText || '').replace(/\s+/g, ' ').trim();
                if (dateHintRe.test(txt)) return triggers[ti];
              }
              return triggers.length > 0 ? triggers[0] : null;
            };

            if (!/\/book/i.test(location.pathname)) {
              var canRetryBook = !window.__pbDistBookTs || (Date.now() - window.__pbDistBookTs > 2500);
              if (canRetryBook) {
                var bookAnchor = document.querySelector('a[href*="/book"]');
                if (bookAnchor) {
                  window.__pbDistBookTs = Date.now();
                  bookAnchor.removeAttribute('target');
                  pressEl(bookAnchor);
                } else {
                  var interactiveEls = document.querySelectorAll('button, a, [role="button"], [data-role="button"]');
                  var exactBtn = null;
                  var partialBtn = null;
                  for (var bi = 0; bi < interactiveEls.length; bi++) {
                    var el = interactiveEls[bi];
                    var bt = (el.innerText || el.getAttribute('aria-label') || '').replace(/\s+/g, ' ').trim();
                    if (!bt || bt.length > 40) continue;
                    if (/^book\s*(?:a\s*)?table$/i.test(bt)) {
                      exactBtn = el;
                      break;
                    }
                    if (!partialBtn && /\bbook\s*(?:a\s*)?table\b/i.test(bt)) {
                      partialBtn = el;
                    }
                  }
                  var targetBtn = exactBtn || partialBtn;
                  if (targetBtn) {
                    window.__pbDistBookTs = Date.now();
                    targetBtn.removeAttribute && targetBtn.removeAttribute('target');
                    pressEl(targetBtn);
                  }
                }
              }
            }
            var parts = targetDateIso.split('-');
            if (parts.length === 3 && /\/book/i.test(location.pathname)) {
              var monthNames = ['jan','feb','mar','apr','may','jun','jul','aug','sep','oct','nov','dec'];
              var dayNum = parseInt(parts[2], 10);
              var monStr = monthNames[parseInt(parts[1], 10) - 1] || '';
              var dateRe = new RegExp('(?:^|\\b)0?' + dayNum + '\\s*' + monStr + '(?:\\b|$)', 'i');

              var selectMealTab = function() {
                if (targetSlot !== 'breakfast' && targetSlot !== 'lunch' && targetSlot !== 'dinner') return;
                var mealBtns = document.querySelectorAll('#tr-mealtime-section [role="button"]');
                for (var mi = 0; mi < mealBtns.length; mi++) {
                  var mTxt = (mealBtns[mi].innerText || '').trim().toLowerCase();
                  if (mTxt === targetSlot) {
                    var cls = String(mealBtns[mi].className || '');
                    if (cls.indexOf('surface-selection') === -1) {
                      pressEl(mealBtns[mi]);
                    }
                    break;
                  }
                }
              };

              var trigger = findDateTrigger();
              var triggerTxt = trigger ? (trigger.innerText || '').replace(/\s+/g, ' ').trim() : '';
              if (trigger && triggerTxt && dateRe.test(triggerTxt)) {
                window.__pbDistDatePicked = targetDateIso;
                selectMealTab();
              } else if (!window.__pbDistDatePicked || window.__pbDistDatePicked !== targetDateIso) {
                if (trigger) {
                  var menuItems = document.querySelectorAll('[role="menu"] [role="menuitem"], [role="menuitem"]');
                  if (menuItems.length === 0) {
                    var alreadyExpanded = trigger.getAttribute('aria-expanded') === 'true' || trigger.getAttribute('data-state') === 'open';
                    var canOpenMenu = !window.__pbDistMenuTs || (Date.now() - window.__pbDistMenuTs > 1200);
                    if (!alreadyExpanded && canOpenMenu) {
                      window.__pbDistMenuTs = Date.now();
                      pressEl(trigger);
                      setTimeout(function() {
                        var items = document.querySelectorAll('[role="menu"] [role="menuitem"], [role="menuitem"]');
                        for (var oi = 0; oi < items.length; oi++) {
                          var oTxt = (items[oi].innerText || '').replace(/\s+/g, ' ').trim();
                          if (dateRe.test(oTxt)) {
                            pressEl(items[oi]);
                            window.__pbDistDatePicked = targetDateIso;
                            setTimeout(selectMealTab, 350);
                            break;
                          }
                        }
                      }, 220);
                    }
                  } else {
                    for (var oi2 = 0; oi2 < menuItems.length; oi2++) {
                      var oTxt2 = (menuItems[oi2].innerText || '').replace(/\s+/g, ' ').trim();
                      if (dateRe.test(oTxt2)) {
                        pressEl(menuItems[oi2]);
                        window.__pbDistDatePicked = targetDateIso;
                        setTimeout(selectMealTab, 350);
                        break;
                      }
                    }
                  }
                }
              } else {
                selectMealTab();
              }
            }
          }
        } catch (_) {}
      })();
    ''';
  }

  /// Watches rendered venue/payment page in background WebView to verify live Pay Bill vs Book Seats
  /// availability, exact mode-specific instant discounts (ignoring site-wide "up to 50%" banners),
  /// convenience fees, cashback, checkout payment-page totals, and slot/date availability.
  static String buildVenueInspectionScript(
    String platformKey, {
    bool isBooking = false,
    bool hasSwiggyOne = false,
    double billAmount = 0,
    String? targetDateIso,
    int guests = 2,
    String targetSlot = 'all',
  }) {
    final key = normalizeKey(platformKey);
    final safeDateIso = (targetDateIso ?? '').replaceAll("'", '');
    final safeSlot = targetSlot.replaceAll("'", '').toLowerCase();
    return '''
      (function() {
        var key = '${key.replaceAll("'", "")}';
        var isBooking = $isBooking;
        var hasSwiggyOne = $hasSwiggyOne;
        var targetBill = ${billAmount.round()};
        var targetDateIso = '$safeDateIso';
        var targetGuests = $guests;
        var targetSlot = '$safeSlot';
'''
        r'''
        try {
          var text = (document.body && document.body.innerText) ? document.body.innerText : '';
          var lower = text.toLowerCase();
          var lines = text.split(/\n+/).map(function(l) { return l.trim(); }).filter(Boolean);
          var btns = Array.from(document.querySelectorAll('button, a, [role="button"]'))
            .map(function(el) { return (el.innerText || el.getAttribute('aria-label') || '').trim(); })
            .filter(Boolean);
          var btnText = btns.join(' | ').toLowerCase();

          var is404 = (/page not found|\b404\b|something went wrong|doesn't exist/i.test(lower) && text.length < 1800);
          var tempClosed = /temporarily closed|permanently closed|not accepting bookings|currently unavailable/i.test(lower);

          var nextData = null;
          try {
            var ndEl = document.getElementById('__NEXT_DATA__');
            if (ndEl && ndEl.textContent) nextData = JSON.parse(ndEl.textContent);
          } catch (_) {}

          var hasPayBill = /(?:pay\s*bill|pay\s*now|magicpay|pay\s+with\s+district|pay\s+via\s+swiggy|payeazy|pay\s+bill\s*&)/i.test(btnText) ||
                           /(?:pay\s*bill\s*(?:now|&)|instant\s+bill\s+pay|save\s+\d+%\s+via\s+(?:district|swiggypay|payeazy|magicpay))/i.test(lower);
          var hasBookSeat = /(?:book\s*(?:a\s*)?table|book\s*seat|book\s*now|book\s*&\s*save|reserve\s*(?:a\s*)?table|select\s*time\s*slot)/i.test(btnText) &&
                            !/no\s+slots\s+available|table\s+booking\s+unavailable/i.test(lower);

          var walkinPct = null;
          var bookingPct = null;
          var cashbackPct = null;
          var creditsAllowed = false;
          var maxRedeemableCredits = null;
          var maxCreditPercent = null;
          var fee = null;
          var coverCharge = null;
          var feePerGuest = null;
          var walkinCap = null;
          var bookingCap = null;
          var walkinMinBill = null;
          var bookingMinBill = null;
          var exactPayableTotal = null;
          var exactDiscountAmount = null;
          var exactFeeAmount = null;
          var retrievedFromPaymentPage = false;
          var paymentPageUnavailable = false;
          var availableSlots = [];
          var bankMatches = [];
          var structuredOffers = [];
          var slotHints = [];
          var primeEligible = null;
          var feeAdjustedAgainstBill = null;
          var structuredOffersParsed = false;

          function pushStructuredOffer(obj) {
            if (!obj || !obj.title) return;
            for (var i = 0; i < structuredOffers.length; i++) {
              if (structuredOffers[i].title === obj.title && (structuredOffers[i].couponCode || '') === (obj.couponCode || '')) {
                return;
              }
            }
            structuredOffers.push(obj);
          }

          function toNum(v) {
            if (typeof v === 'number' && isFinite(v)) return v;
            if (typeof v === 'string') {
              var n = parseFloat(v.replace(/,/g, '').trim());
              if (isFinite(n)) return n;
            }
            return null;
          }

          function inferBrandFromLogo(logo) {
            var s = String(logo || '').toLowerCase();
            var m = s.match(/logo_([a-z0-9]+)/i);
            return m ? m[1] : s.replace(/.*\//, '').replace(/\.[a-z]+$/, '');
          }

          var pp = nextData && nextData.props && nextData.props.pageProps ? nextData.props.pageProps : null;

          // --- 1. EazyDiner structured SSR/Checkout ---
          if (key === 'eazydiner') {
            var payRequiresBooking = /payment\s+can\s+be\s+only\s+made\s+against\s+a\s+booking|not\s+accepting\s+payeazy/i.test(lower);
            if (payRequiresBooking) {
              hasPayBill = false;
              walkinPct = 0;
            }
            if (pp && pp.paymentData && pp.paymentData.data) {
              structuredOffersParsed = true;
              retrievedFromPaymentPage = true;
              var pd = pp.paymentData.data;
              if (!payRequiresBooking) hasPayBill = true;
              var rd = pd.restaurant_discount;
              var rdVal = rd && rd.discount ? toNum(rd.discount.value) : null;
              if (rdVal !== null && rdVal > 0 && !payRequiresBooking) {
                walkinPct = rdVal;
                var rdCap = toNum(rd.discount.maximum_discount);
                var rdMin = toNum(rd.discount.minimum_transaction);
                if (rdCap !== null) walkinCap = rdCap;
                if (rdMin !== null) walkinMinBill = rdMin;
                primeEligible = true;
              } else {
                walkinPct = 0;
              }
              if (Array.isArray(pd.coupons_listing)) {
                for (var c = 0; c < pd.coupons_listing.length && structuredOffers.length < 35; c++) {
                  var cp = pd.coupons_listing[c];
                  var dd = cp.discount_details || {};
                  var brand = inferBrandFromLogo(cp.logo);
                  var cpCode = String(cp.code || '').trim();
                  var subH = String(cp.sub_heading || cp.subtitle || '').trim();
                  var fullTitle = ((cp.title || '') + ' ' + subH).trim();
                  var matchBrand = (cpCode + ' ' + brand + ' ' + fullTitle).trim();
                  var cpMethods = Array.isArray(cp.payment_method) ? cp.payment_method : (cp.payment_method ? [String(cp.payment_method)] : []);
                  var isCashCp = String(dd.type || '').indexOf('cashback') === 0 || /cashback/i.test(fullTitle);
                  var ddVal = toNum(dd.value);
                  var ddMax = toNum(dd.max_discount);
                  var cpPct = dd.type === 'percentage' && ddVal !== null ? ddVal : 0;
                  var cpFlat = dd.type === 'flat' && ddVal !== null
                      ? ddVal
                      : (isCashCp && ddMax !== null ? ddMax : 0);
                  var cpCap = dd.type === 'percentage' && ddMax !== null ? ddMax : null;
                  var cpMin = toNum(cp.min_transaction_value) || 0;
                  if (cpPct > 0 || cpFlat > 0) {
                    pushStructuredOffer({
                      title: (brand ? (brand.toUpperCase() + ' — ') : '') + fullTitle + (cpCode ? (' (' + cpCode + ')') : ''),
                      percent: cpPct,
                      flat: cpFlat,
                      cap: cpCap,
                      minBill: cpMin,
                      cashback: isCashCp,
                      couponCode: cpCode || null,
                      methods: cpMethods,
                      matchText: matchBrand.toLowerCase()
                    });
                  }
                }
              }
            } else if (pp && pp.detailPageV2 && pp.detailPageV2.data) {
              structuredOffersParsed = true;
              var ed = pp.detailPageV2.data;
              var off = ed.offers || {};
              var bwDiscVal = off.best_walkin && off.best_walkin.discount ? toNum(off.best_walkin.discount.value) : null;
              if (bwDiscVal !== null && bwDiscVal > 0) {
                walkinPct = bwDiscVal;
                var bwCap = toNum(off.best_walkin.discount.maximum_discount);
                var bwMin = toNum(off.best_walkin.discount.minimum_transaction);
                if (bwCap !== null) walkinCap = bwCap;
                if (bwMin !== null) walkinMinBill = bwMin;
                hasPayBill = !payRequiresBooking;
                primeEligible = true;
              } else {
                walkinPct = 0;
                if (ed.accepts_eazypay === true && !payRequiresBooking) {
                  hasPayBill = true;
                  primeEligible = true;
                }
              }
              var bdRaw = off.best_deals;
              var bdList = Array.isArray(bdRaw) ? bdRaw : (bdRaw ? [bdRaw] : []);
              var bestBdPct = null;
              var ezHasUntimedDeal = false;
              var ezSlotSet = [];
              for (var bi = 0; bi < bdList.length; bi++) {
                var bd = bdList[bi];
                if (bd && bd.offer_type === 'prime') primeEligible = true;
                var bdVal = bd && bd.discount ? toNum(bd.discount.value) : null;
                if (bdVal !== null) {
                  if (bestBdPct === null || bdVal > bestBdPct) {
                    bestBdPct = bdVal;
                    bookingCap = toNum(bd.discount.maximum_discount);
                    bookingMinBill = toNum(bd.discount.minimum_transaction);
                  }
                  if (bdVal > 0) primeEligible = true;
                  var bdSlot = String(bd.time_slot || bd.timings || bd.valid_timings || bd.subtitle || '');
                  if (bdSlot) {
                    slotHints.push(bdVal + '% ' + bdSlot);
                    var bsl = bdSlot.toLowerCase();
                    var bdMatchedAny = false;
                    if (/breakfast|brunch|morning/.test(bsl)) { if (ezSlotSet.indexOf('breakfast') === -1) ezSlotSet.push('breakfast'); bdMatchedAny = true; }
                    if (/lunch|afternoon/.test(bsl)) { if (ezSlotSet.indexOf('lunch') === -1) ezSlotSet.push('lunch'); bdMatchedAny = true; }
                    if (/dinner|evening|night/.test(bsl)) { if (ezSlotSet.indexOf('dinner') === -1) ezSlotSet.push('dinner'); bdMatchedAny = true; }
                    if (!bdMatchedAny || /all\s*day|anytime/.test(bsl)) ezHasUntimedDeal = true;
                  } else if (bdVal > 0) {
                    ezHasUntimedDeal = true;
                  }
                }
              }
              if (!ezHasUntimedDeal && ezSlotSet.length > 0) {
                for (var esi = 0; esi < ezSlotSet.length; esi++) {
                  if (availableSlots.indexOf(ezSlotSet[esi]) === -1) availableSlots.push(ezSlotSet[esi]);
                }
              }
              if (bestBdPct !== null) {
                bookingPct = bestBdPct;
                hasBookSeat = true;
              } else {
                bookingPct = 0;
                if (ed.bookable === true) hasBookSeat = true;
              }
              if (ed.is_prime === true) primeEligible = true;
              if (primeEligible === null) primeEligible = false;
              var pCoupons = (off.payment_offers && Array.isArray(off.payment_offers.coupons)) ? off.payment_offers.coupons : [];
              for (var pci = 0; pci < pCoupons.length && structuredOffers.length < 36; pci++) {
                var pc = pCoupons[pci];
                var pcDisc = pc.discount || {};
                var pcType = String(pcDisc.type || '');
                var pcVal = typeof pcDisc.value === 'number' ? pcDisc.value : 0;
                var pcCap = typeof pcDisc.maximum_discount === 'number' ? pcDisc.maximum_discount : null;
                var pcMin = typeof pcDisc.minimum_transaction === 'number' ? pcDisc.minimum_transaction : 0;
                var pcCash = pcType.indexOf('cashback') === 0;
                if (!pcCash && pcVal <= 0) continue;
                var codeTxt = (pc.coupon_code || pc.code || '').trim();
                var methods = Array.isArray(pc.payment_method) ? pc.payment_method : [];
                var cardTxt = (pc.name || '') + ' ' + (pc.applicable_cards || '') + ' ' + codeTxt;
                pushStructuredOffer({
                  title: ((pc.name || '') + ' — ' + (pc.title || '')).trim(),
                  percent: pcType === 'percentage' ? pcVal : 0,
                  flat: pcType === 'flat' ? pcVal : (pcCash ? (pcCap || pcVal || 0) : 0),
                  cap: pcType === 'percentage' ? pcCap : null,
                  minBill: pcMin,
                  cashback: pcCash,
                  couponCode: codeTxt || null,
                  methods: methods,
                  matchText: cardTxt.toLowerCase()
                });
              }
            }
            // Checkout page DOM override if already on /user/checkout/payeazy
            var rdDom = text.match(/Restaurant\s+Discount\s*\(\s*(\d+(?:\.\d+)?)\s*%\s*\)/i);
            if (rdDom && !payRequiresBooking) {
              walkinPct = parseFloat(rdDom[1]);
              hasPayBill = true;
              primeEligible = true;
            }
            if (isBooking) fee = 0;
            // EazyPoints ONLY if explicit deduction/toggle exists on bill pay checkout
            creditsAllowed = /\b(?:use|redeem|apply)\s+(?:\d[\d,]*\s+)?eazypoints\b|eazypoints\s+(?:discount|applied)\s*[:\-]?\s*-?\s*₹/i.test(lower);
            if (!creditsAllowed) maxRedeemableCredits = 0;
          }

          // --- 2. Magicpin structured SSR ---
          if (key === 'magicpin' && pp && (pp.merchantData || pp.merchantDetails)) {
            structuredOffersParsed = true;
            var md = pp.merchantData || pp.merchantDetails;
            var commercialsMp = (md.commercials && md.commercials.magicPay) ? md.commercials.magicPay : null;
            var isMp = md.isMagicpayAvailable === true || (commercialsMp && commercialsMp.available === true);
            var mpPctVal = 0;
            if (typeof md.magicpayPercent === 'number') mpPctVal = md.magicpayPercent;
            else if (typeof md.magicpay_percentage === 'number') mpPctVal = md.magicpay_percentage;
            else if (commercialsMp && typeof commercialsMp.savePercentage === 'number') mpPctVal = commercialsMp.savePercentage;

            walkinPct = mpPctVal > 0 ? mpPctVal : 0;
            if (isMp || walkinPct > 0) hasPayBill = true;

            if (md.bookingWidget) {
              var bwVal = (md.bookingWidget.title && md.bookingWidget.title.value) ? String(md.bookingWidget.title.value) : '';
              var bwM = bwVal.match(/(\d+(?:\.\d+)?)\s*%/);
              if (bwM) bookingPct = parseFloat(bwM[1]);
              if (md.bookingWidget.cta || bwVal) hasBookSeat = true;
            }
            if (bookingPct === null) bookingPct = 0;
            if (isBooking) fee = 0;
            if (Array.isArray(md.paymentOffers)) {
              for (var mpi = 0; mpi < md.paymentOffers.length && structuredOffers.length < 15; mpi++) {
                var mpo = md.paymentOffers[mpi];
                var mpTxt = String(mpo.title || mpo.offerText || mpo.description || '').trim();
                if (!mpTxt) continue;
                var mpPm = mpTxt.match(/(\d+(?:\.\d+)?)\s*%/);
                var mpFm = mpTxt.match(/₹\s*([\d,]+)/);
                var mpPctO = mpPm ? parseFloat(mpPm[1]) : 0;
                var mpFlatO = mpPctO === 0 && mpFm ? parseFloat(mpFm[1].replace(/,/g, '')) : 0;
                if (mpPctO > 0 || mpFlatO > 0) {
                  pushStructuredOffer({
                    title: mpTxt.slice(0, 80),
                    percent: mpPctO,
                    flat: mpFlatO,
                    cashback: /cashback/i.test(mpTxt),
                    matchText: mpTxt.toLowerCase()
                  });
                }
              }
            }
            // Store SSR maxMagicpointsUsable governs voucher deals rather than stacking extra
            // credits on top of MagicPay % bill payments (empirical check shows MagicPay uses
            // magicPoints 1:1 up to magicpay_percent — never % off + extra magicPoints).
            creditsAllowed = false;
            maxRedeemableCredits = 0;
            maxCreditPercent = null;
          }

          // --- 3. Swiggy Dineout structured __NEXT_DATA__ (handles WALK-IN, PREBOOK, OneExclusive, & title %) ---
          if (key === 'swiggy' && pp && pp.widgetResponse) {
            var walkinFound = null;
            var prebookFound = null;
            var hasWalkinTab = false;
            var hasPrebookTab = false;
            var swHasUntimedPrebook = false;
            var swCoverFee = null;
            var stack = [pp.widgetResponse];
            var guard = 0;
            while (stack.length > 0 && guard++ < 3500) {
              var node = stack.pop();
              if (!node || typeof node !== 'object') continue;
              if (Array.isArray(node)) {
                for (var ai = node.length - 1; ai >= 0; ai--) stack.push(node[ai]);
                continue;
              }
              if (node.addOnOffer && Array.isArray(node.addOnOffer.offers)) {
                for (var aoi = 0; aoi < node.addOnOffer.offers.length && structuredOffers.length < 25; aoi++) {
                  var ao = node.addOnOffer.offers[aoi];
                  if (!ao) continue;
                  var aoTitle = String(ao.title || '');
                  var aoDesc = String(ao.description || '');
                  var aoSub = (ao.secondarySubtext && ao.secondarySubtext.title) ? String(ao.secondarySubtext.title) : '';
                  var aoTnc = (ao.tnc && Array.isArray(ao.tnc.texts)) ? ao.tnc.texts.join(' | ') : '';
                  var aoCode = String(ao.couponCode || ao.coupon_code || '').trim();
                  var aoComb = (aoTitle + ' ' + aoDesc + ' ' + aoTnc).trim();
                  var aoPctM = aoTitle.match(/(\d+(?:\.\d+)?)\s*%/);
                  var aoFlatM = aoTitle.match(/₹\s*([\d,]+)/);
                  var aoCapM = aoComb.match(/(?:maximum\s*(?:discount|cashback)|up\s*to)\s*(?:of\s*)?₹\s*([\d,]+)/i);
                  var aoMinM = aoSub.match(/₹\s*([\d,]+)\s*or more/i) || aoComb.match(/minimum\s*(?:bill|order|transaction)(?:\s*value)?\s*(?:of\s*)?₹\s*([\d,]+)/i);
                  var aoPct = aoPctM ? parseFloat(aoPctM[1]) : 0;
                  var aoFlat = aoPct === 0 && aoFlatM ? parseFloat(aoFlatM[1].replace(/,/g, '')) : 0;
                  if (aoPct > 0 || aoFlat > 0) {
                    pushStructuredOffer({
                      title: aoDesc ? (aoTitle + ' (' + aoDesc + ')') : aoTitle,
                      percent: aoPct,
                      flat: aoFlat,
                      cap: aoCapM ? parseFloat(aoCapM[1].replace(/,/g, '')) : null,
                      minBill: aoMinM ? parseFloat(aoMinM[1].replace(/,/g, '')) : 0,
                      cashback: /cashback/i.test(aoTitle + ' ' + aoDesc),
                      couponCode: aoCode || null,
                      matchText: aoComb.toLowerCase()
                    });
                  }
                }
              }
              if (node.dineCashInfo && Array.isArray(node.dineCashInfo.offers)) {
                hasPayBill = true;
                for (var di = 0; di < node.dineCashInfo.offers.length; di++) {
                  var dco = node.dineCashInfo.offers[di];
                  var dcTxt = ((dco.title || '') + ' ' + (dco.description || '')).toLowerCase();
                  var dcM = dcTxt.match(/(\d+(?:\.\d+)?)\s*%\s*cashback/);
                  if (dcM) cashbackPct = Math.max(cashbackPct || 0, parseFloat(dcM[1]));
                }
              }
              if (node.tabsOfferInfo && Array.isArray(node.tabsOfferInfo.offersTab)) {
                structuredOffersParsed = true;
                var tabs = node.tabsOfferInfo.offersTab;
                for (var ti = 0; ti < tabs.length; ti++) {
                  var tb = tabs[ti];
                  if (!tb || typeof tb !== 'object') continue;
                  var tInfo = tb.tabInfo || {};
                  var tid = String(tInfo.id || '').toUpperCase();
                  var ttitle = String(tInfo.title || '').toLowerCase();
                  var isPreTab = /PRE[-_ ]?BOOK|DEAL/.test(tid) || /pre-?book/.test(ttitle);
                  var isWalkTab = /WALK[-_ ]?IN|PAY[-_ ]?BILL/.test(tid) || /walk-?in|pay\s*bill/.test(ttitle);
                  if (isPreTab) { hasPrebookTab = true; hasBookSeat = true; }
                  if (isWalkTab) { hasWalkinTab = true; hasPayBill = true; }

                  var tOffers = (tb.tabOffers && Array.isArray(tb.tabOffers.offers)) ? tb.tabOffers.offers : [];
                  for (var oi = 0; oi < tOffers.length; oi++) {
                    var of = tOffers[oi];
                    if (!of || of.isAvailable === false) continue;
                    var calloutStr = JSON.stringify(of.offerCallout || []) + ' ' +
                                     JSON.stringify(of.offerTheme || {}) + ' ' +
                                     JSON.stringify((of.analytics && of.analytics.context) || '');
                    var isOneOnly = /oneexclusive|one_exclusive/i.test(calloutStr);
                    if (isOneOnly && !hasSwiggyOne) continue;

                    var pctVal = null;
                    if (of.discountInfo && of.discountInfo.discountType === 'DISCOUNT_TYPE_PERCENTAGE' &&
                        typeof of.discountInfo.discountValue === 'number') {
                      pctVal = of.discountInfo.discountValue;
                    } else {
                      var tm = String(of.title || '').match(/(\d+(?:\.\d+)?)\s*%/);
                      if (tm) pctVal = parseFloat(tm[1]);
                    }
                    if (pctVal !== null && pctVal > 0 && pctVal <= 70) {
                      if (isPreTab) {
                        var sTxt = String(of.title || '') + ' ' + String(of.description || '');
                        var sHasMeal = /breakfast|brunch|lunch|dinner/i.test(sTxt);
                        if (!sHasMeal || /all\s*day|anytime/i.test(sTxt)) {
                          swHasUntimedPrebook = true;
                        } else {
                          if (/breakfast|brunch/i.test(sTxt) && availableSlots.indexOf('breakfast') === -1) availableSlots.push('breakfast');
                          if (/lunch/i.test(sTxt) && availableSlots.indexOf('lunch') === -1) availableSlots.push('lunch');
                          if (/dinner/i.test(sTxt) && availableSlots.indexOf('dinner') === -1) availableSlots.push('dinner');
                        }
                        var matchesRequestedSlot = targetSlot === 'all' ||
                            !sHasMeal ||
                            new RegExp(targetSlot, 'i').test(sTxt);
                        if (matchesRequestedSlot) {
                          prebookFound = prebookFound === null ? pctVal : Math.max(prebookFound, pctVal);
                        }
                        if (/breakfast|brunch|lunch|dinner/i.test(sTxt)) slotHints.push(pctVal + '% ' + sTxt.slice(0, 60));
                        var bfM = String(of.description || '').match(/(?:booking\s*fee|cover\s*charge):\s*₹\s*([\d,]+)/i);
                        if (bfM) {
                          swCoverFee = parseFloat(bfM[1].replace(/,/g, ''));
                          feeAdjustedAgainstBill = true;
                          if (/per\s*(?:guest|person|diner|seat)|\/\s*(?:guest|person)/i.test(String(of.description || ''))) {
                            feePerGuest = true;
                          }
                        }
                      } else if (isWalkTab) {
                        walkinFound = walkinFound === null ? pctVal : Math.max(walkinFound, pctVal);
                      }
                    }
                  }
                }
              }
              var keys = Object.keys(node);
              for (var ki = 0; ki < keys.length; ki++) {
                var kName = keys[ki];
                if (kName === 'analytics' || kName === 'tnc' || kName === 'infos') continue;
                stack.push(node[kName]);
              }
            }
            if (structuredOffersParsed) {
              walkinPct = walkinFound !== null ? walkinFound : 0;
              bookingPct = prebookFound !== null ? prebookFound : 0;
              if (hasWalkinTab) hasPayBill = true;
              if (hasPrebookTab) hasBookSeat = true;
              if (swHasUntimedPrebook) availableSlots = [];
            }
            if (swCoverFee !== null) coverCharge = swCoverFee;
            if (isBooking) fee = 0;
            creditsAllowed = /\b(?:use|apply)\s+(?:₹\s*\d+\s+)?dinecash\b|dinecash\s+applied\s*[:\-]?\s*-?\s*₹/i.test(lower);
            if (!creditsAllowed) maxRedeemableCredits = 0;
          }

          // --- 4. District structured __next_f + card-scoped extraction ---
          if (key === 'district') {
            hasPayBill = /pay\s*bill|pay\s+on\s+district|pay\s+via\s+district/i.test(btnText) ||
                         /pay\s*bill\s*(?:&|offer)|district\s+pay\s+offer/i.test(lower);
            hasBookSeat = /book\s*(?:a\s*)?table|book\s*slot|reserve/i.test(btnText) &&
                          !/no\s+tables\s+available/i.test(lower);

            try {
              var nextStream = '';
              var scriptEls = document.scripts || [];
              for (var si = 0; si < scriptEls.length; si++) {
                var st = scriptEls[si].textContent || '';
                if (!st) continue;
                if (st.indexOf('__next_f') !== -1) {
                  var pushRe = /self\.__next_f\.push\(\[\s*1\s*,\s*("(?:[^"\\]|\\.)*")\s*\]\)/g;
                  var pmChunk;
                  while ((pmChunk = pushRe.exec(st)) !== null) {
                    try { nextStream += JSON.parse(pmChunk[1]); } catch (_) {}
                  }
                }
                if (st.indexOf('"allOffers":') !== -1) nextStream += st;
              }
              if (/"payNow"\s*:/.test(nextStream)) hasPayBill = true;
              function readJsonArrayAfter(src, marker) {
                var idx = src.indexOf(marker);
                if (idx === -1) return null;
                var start = idx + marker.length - 1;
                var d = 0, ins = false, end = -1;
                for (var j = start; j < src.length; j++) {
                  var c = src[j];
                  if (ins) { if (c === '\\') j++; else if (c === '"') ins = false; }
                  else if (c === '"') ins = true;
                  else if (c === '[') d++;
                  else if (c === ']') { d--; if (d === 0) { end = j; break; } }
                }
                if (end === -1) return null;
                try { return JSON.parse(src.substring(start, end + 1)); } catch (_) { return null; }
              }
              var distOffers = readJsonArrayAfter(nextStream, '"allOffers":[');
              if (Array.isArray(distOffers)) {
                structuredOffersParsed = true;
                var distW = 0;
                var distB = 0;
                for (var doi = 0; doi < distOffers.length; doi++) {
                  var doItem = distOffers[doi];
                  if (!doItem || typeof doItem !== 'object') continue;
                  var doHead = String(doItem.offerTitle || '');
                  var doMatch = doHead.match(/(\d+(?:\.\d+)?)\s*%/);
                  var doPct = doMatch ? parseFloat(doMatch[1]) : 0;
                  var doCtx = (String(doItem.title || '') + ' ' + String(doItem.subTitle || '')).toLowerCase();
                  if (/no\s*booking|valid\s*all\s*day|walk-?in|pay\s*bill/.test(doCtx)) {
                    if (doPct > distW) distW = doPct;
                    hasPayBill = true;
                  } else {
                    if (doPct > distB) distB = doPct;
                    hasBookSeat = true;
                    if (/cover\s*charge|redeemable/i.test(doCtx)) {
                      feeAdjustedAgainstBill = true;
                      var dCovM = doCtx.match(/cover(?:\s*charge)?\s*(?:of|:)?\s*₹\s*([\d,]+)/i);
                      if (dCovM) {
                        coverCharge = parseFloat(dCovM[1].replace(/,/g, ''));
                        if (/per\s*(?:guest|person|diner|seat)|\/\s*(?:guest|person)/i.test(doCtx)) feePerGuest = true;
                      }
                    }
                    if (/lunch|dinner/i.test(doCtx)) slotHints.push(doPct + '% ' + doCtx.slice(0, 60));
                  }
                }
                walkinPct = distW;
                bookingPct = distB;
              }
              var distBank = readJsonArrayAfter(nextStream, '"bankOffers":[');
              if (Array.isArray(distBank)) {
                for (var dbi = 0; dbi < distBank.length && structuredOffers.length < 20; dbi++) {
                  var db = distBank[dbi];
                  if (!db || typeof db !== 'object') continue;
                  var dbTitle = String(db.title || '').trim();
                  var dbSub = String(db.subTitle || '');
                  var dbItems = Array.isArray(db.items) ? db.items.join(' | ') : '';
                  var dbPm = dbTitle.match(/(\d+(?:\.\d+)?)\s*%/);
                  var dbFm = dbTitle.match(/Flat\s*₹\s*([\d,]+)/i);
                  var dbCapM = dbTitle.match(/up\s*to\s*₹\s*([\d,]+)/i);
                  var dbMinM = dbSub.match(/₹\s*([\d,]+)\s*or more/i);
                  var dbPctO = dbPm ? parseFloat(dbPm[1]) : 0;
                  var dbFlatO = dbPctO === 0 && dbFm ? parseFloat(dbFm[1].replace(/,/g, '')) : 0;
                  if (dbPctO > 0 || dbFlatO > 0) {
                    pushStructuredOffer({
                      title: dbTitle,
                      percent: dbPctO,
                      flat: dbFlatO,
                      cap: dbCapM ? parseFloat(dbCapM[1].replace(/,/g, '')) : null,
                      minBill: dbMinM ? parseFloat(dbMinM[1].replace(/,/g, '')) : 0,
                      cashback: /cashback/i.test(dbTitle + ' ' + dbItems),
                      matchText: (dbTitle + ' ' + dbItems).toLowerCase()
                    });
                  }
                }
              }
            } catch (_) {}

            if (!structuredOffersParsed) {
              var cardEls = document.querySelectorAll('div, li, section');
              for (var ci = 0; ci < cardEls.length; ci++) {
                var cTxt = (cardEls[ci].innerText || '').trim();
                if (!cTxt || cTxt.length > 160) continue;
                var cLow = cTxt.toLowerCase();
                if (/up\s*to\s*\d|cashback|dinecoins|hdfc|icici|axis|sbi|kotak|hsbc|indusind|amex|idfc|credit\s*card|debit\s*card|rupay|upi/.test(cLow)) continue;
                var cPctM = cTxt.match(/(\d+(?:\.\d+)?)\s*%/);
                if (!cPctM) continue;
                var cVal = parseFloat(cPctM[1]);
                if (cVal <= 0 || cVal > 70) continue;
                if (/no\s*booking|valid\s*all\s*day|walk-?in/.test(cLow)) {
                  walkinPct = Math.max(walkinPct || 0, cVal);
                  hasPayBill = true;
                } else if (/slots?\s*left|pre-?book|\bfrom\s+\d/.test(cLow)) {
                  bookingPct = Math.max(bookingPct || 0, cVal);
                  hasBookSeat = true;
                }
              }
            }

            var cbDom = text.match(/(\d+(?:\.\d+)?)\s*%\s*cashback[^.\n]{0,60}(?:dinecoins|after\s*payment)/i);
            if (cbDom) cashbackPct = parseFloat(cbDom[1]);

            // On District /book page, scope live meal tabs & offer tiles strictly to #tr-mealtime-section and #tr-offer-section
            if (isBooking && /\/book/i.test(location.pathname)) {
              var mealSectionEl = document.getElementById('tr-mealtime-section');
              var offerSectionEl = document.getElementById('tr-offer-section');
              if (mealSectionEl || offerSectionEl) {
                hasBookSeat = true;
              }
              var activeTab = '';
              var mealTabs = document.querySelectorAll('#tr-mealtime-section [role="button"]');
              if (mealTabs.length === 0) {
                mealTabs = document.querySelectorAll('button, [role="tab"]');
              }
              for (var ti2 = 0; ti2 < mealTabs.length; ti2++) {
                var tt = (mealTabs[ti2].innerText || '').trim().toLowerCase();
                if (tt === 'breakfast' || tt === 'lunch' || tt === 'dinner') {
                  if (availableSlots.indexOf(tt) === -1) availableSlots.push(tt);
                  if (String(mealTabs[ti2].className || '').indexOf('surface-selection') !== -1) {
                    activeTab = tt;
                  }
                }
              }
              var slotMissing = availableSlots.length > 0 &&
                  targetSlot !== 'all' &&
                  availableSlots.indexOf(targetSlot) === -1;
              var offerTiles = document.querySelectorAll('#tr-offer-section .tile-item');
              var onRequestedTab = targetSlot === 'all' || !activeTab || activeTab === targetSlot;
              if (slotMissing) {
                retrievedFromPaymentPage = true;
              } else if (offerTiles.length > 0 && onRequestedTab) {
                var bestTilePct = -1;
                var bestTileCover = null;
                var bestTilePerGuest = false;
                for (var oi3 = 0; oi3 < offerTiles.length; oi3++) {
                  var tile = offerTiles[oi3];
                  if (tile.getAttribute('data-disabled') === 'true') continue;
                  var tileTxt = (tile.innerText || '').replace(/\s+/g, ' ').trim();
                  var tPctM = tileTxt.match(/flat\s*(\d+(?:\.\d+)?)\s*%\s*off/i) || tileTxt.match(/(\d+(?:\.\d+)?)\s*%\s*off/i);
                  var tPct = tPctM ? parseFloat(tPctM[1]) : 0;
                  var tCovM = tileTxt.match(/redeemable\s*cover\s*charge\s*[:\-]?\s*₹\s*([\d,]+)\s*(?:\/\s*(?:guest|person))?/i);
                  if (tPct > bestTilePct && tPct <= 70) {
                    bestTilePct = tPct;
                    if (tCovM) {
                      bestTileCover = parseFloat(tCovM[1].replace(/,/g, ''));
                      bestTilePerGuest = /\/\s*(?:guest|person)|per\s*(?:guest|person)/i.test(tCovM[0]);
                    } else {
                      bestTileCover = null;
                      bestTilePerGuest = false;
                    }
                  }
                }
                if (bestTilePct >= 0) {
                  bookingPct = bestTilePct;
                  if (bestTileCover !== null) {
                    coverCharge = bestTileCover;
                    feeAdjustedAgainstBill = true;
                    feePerGuest = bestTilePerGuest;
                  }
                  retrievedFromPaymentPage = true;
                }
              } else if (onRequestedTab) {
                var offerSec = document.getElementById('tr-offer-section');
                if (offerSec) {
                  var secTxt = (offerSec.innerText || '').trim();
                  var secPctM = secTxt.match(/flat\s*(\d+(?:\.\d+)?)\s*%\s*off/i);
                  if (secPctM) {
                    var sVal = parseFloat(secPctM[1]);
                    if (sVal > 0 && sVal <= 70) {
                      bookingPct = sVal;
                      retrievedFromPaymentPage = true;
                    }
                  }
                }
              }
              if (retrievedFromPaymentPage && targetDateIso) {
                var allTrigs = document.querySelectorAll('button[aria-haspopup="menu"], button[aria-label="Dropdown"]');
                var dateHintRe2 = /\b(?:today|tomorrow|mon|tue|wed|thu|fri|sat|sun)\b|\d{1,2}\s*(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\b/i;
                var trig = allTrigs.length > 0 ? allTrigs[0] : null;
                for (var dti = 0; dti < allTrigs.length; dti++) {
                  var dtTxt = (allTrigs[dti].innerText || '').replace(/\s+/g, ' ').trim();
                  if (dateHintRe2.test(dtTxt)) { trig = allTrigs[dti]; break; }
                }
                var trigTxt = trig ? (trig.innerText || '').replace(/\s+/g, ' ').trim() : '';
                var dParts = targetDateIso.split('-');
                if (trigTxt && dParts.length === 3) {
                  var mNames = ['jan','feb','mar','apr','may','jun','jul','aug','sep','oct','nov','dec'];
                  var dRe = new RegExp('(?:^|\\b)0?' + parseInt(dParts[2], 10) + '\\s*' + (mNames[parseInt(dParts[1], 10) - 1] || '') + '(?:\\b|$)', 'i');
                  if (!dRe.test(trigTxt)) {
                    retrievedFromPaymentPage = false;
                  }
                }
              }
            } else if (!isBooking) {
              // District web has no bill-amount Pay Bill checkout screen (bill payment is app-only).
              var hasBillInput = !!document.querySelector('input[placeholder*="amount" i], input[placeholder*="bill" i], input[inputmode="decimal"]');
              if (!hasBillInput) {
                paymentPageUnavailable = true;
              }
            }

            if (isBooking) fee = 0;
            creditsAllowed = /\b(?:use|apply)\s+(?:₹\s*\d+\s+)?(?:district\s*)?credits\b|credits\s+applied\s*[:\-]?\s*-?\s*₹/i.test(lower);
            if (!creditsAllowed) maxRedeemableCredits = 0;
          }

          // --- Payment Page Live Summary Extraction (Walk-in checkout DOM after billAmount is filled) ---
          if (!isBooking && targetBill > 0) {
            var payLineRe = /(?:to\s*pay|you\s*pay|total\s*payable|amount\s*to\s*pay|final\s*(?:bill|amount|payable)|net\s*payable)\s*[:\-]?\s*₹\s*([\d,]+(?:\.\d+)?)/i;
            var discLineRe = /(?:restaurant\s*discount|instant\s*discount|offer\s*discount|magicpay\s*(?:discount|savings))\s*[:\-]?\s*[-−]?\s*₹\s*([\d,]+(?:\.\d+)?)/i;
            var feeLineRe = /(?:convenience|platform|internet\s*handling)\s*fee\s*(?:\+?\s*gst)?\s*[:\-]?\s*\+?\s*₹\s*([\d,]+(?:\.\d+)?)/i;
            var gstLineRe = /\bgst\s*(?:@\s*18%)?\s*(?:on\s*(?:platform|convenience)\s*fee)?\s*[:\-]?\s*\+?\s*₹\s*([\d,]+(?:\.\d+)?)/i;

            var pmPay = text.match(payLineRe);
            if (pmPay) {
              var pNum = parseFloat(pmPay[1].replace(/,/g, ''));
              if (isFinite(pNum) && pNum > 0 && pNum <= targetBill * 1.2) {
                exactPayableTotal = pNum;
              }
            }
            var pmDisc = text.match(discLineRe);
            if (pmDisc) {
              var dNum = parseFloat(pmDisc[1].replace(/,/g, ''));
              if (isFinite(dNum) && dNum >= 0 && dNum <= targetBill) {
                exactDiscountAmount = dNum;
              }
            }
            var pmFee = text.match(feeLineRe);
            if (pmFee) {
              var fNum = parseFloat(pmFee[1].replace(/,/g, ''));
              if (isFinite(fNum) && fNum >= 0 && fNum <= targetBill * 0.35) {
                exactFeeAmount = fNum;
                var pmGst = text.match(gstLineRe);
                if (pmGst && !/gst/i.test(pmFee[0])) {
                  var gNum = parseFloat(pmGst[1].replace(/,/g, ''));
                  if (isFinite(gNum) && gNum >= 0 && gNum <= fNum * 0.3) {
                    exactFeeAmount = Math.round((exactFeeAmount + gNum) * 100) / 100;
                  }
                }
                fee = exactFeeAmount;
              }
            }
            var billInputEl = document.querySelector('input.enter-amount, input[placeholder*="amount" i], input[placeholder*="bill" i], input[inputmode="decimal"], input[inputmode="numeric"]');
            var billEntered = billInputEl && String(billInputEl.value || '').replace(/[^0-9]/g, '') === String(targetBill);
            if (billEntered && (exactPayableTotal !== null || exactFeeAmount !== null)) {
              retrievedFromPaymentPage = true;
            }
          }

          // --- Fallback strict-context DOM offer parser (ONLY when structured SSR/JSON missing; never confuses Pre-book/Vouchers with Walk-in) ---
          if (!structuredOffersParsed && (walkinPct === null || bookingPct === null)) {
            for (var li = 0; li < lines.length; li++) {
              var ln = lines[li];
              if (ln.length > 90) continue;
              if (/up\s*to\s*\d|cashback|dinecoins|district\s*pass|prime|voucher|hdfc|icici|axis|sbi|kotak|hsbc|indusind|amex|idfc|credit\s*card|debit\s*card|rupay|upi/i.test(ln)) {
                continue;
              }
              var pm = ln.match(/(?:^|\b)(?:flat|save)?\s*(\d+(?:\.\d+)?)\s*%\s*(?:off|discount)?\b/i);
              if (!pm) continue;
              if (!/(?:flat|save|off|discount)/i.test(ln)) continue;
              var val = parseFloat(pm[1]);
              if (val <= 0 || val > 70) continue;
              var around = ((lines[li - 1] || '') + ' ' + ln + ' ' + (lines[li + 1] || '')).toLowerCase();
              if (/book\s*(?:a\s*)?table|book\s*&\s*save|pre-?book|slots?\s*left|table\s*booking|booking\s*fee/.test(around)) {
                bookingPct = bookingPct === null ? val : Math.max(bookingPct, val);
              } else if (/(?:pay\s*bill\s*offer|no\s*booking|walk-?in|valid\s*all\s*day|via\s*magicpay|pay\s*bill\s*via\s*swiggy|payeazy)/.test(around) &&
                         !/(?:book|pre-?book|slot|voucher)/.test(around)) {
                if (walkinPct === null) walkinPct = val;
              }
            }
          }

          // Convenience fee from live DOM (never forces cover charge or ₹15/₹25 convenience fee on table booking)
          var freeFee = /(?:convenience|platform|booking)\s*fee\s*[:\-]?\s*(?:₹\s*0\b|free\b)/i.test(text);
          if (freeFee) {
            fee = 0;
          } else if (!isBooking) {
            var feeMatch = text.match(/(?:convenience|platform)\s*fee\s*(?:of)?\s*[:\-]?\s*₹\s*(\d+(?:\.\d+)?)/i) ||
                           text.match(/₹\s*(\d+(?:\.\d+)?)\s*(?:convenience|platform)\s*fee/i);
            if (feeMatch) fee = parseFloat(feeMatch[1]);
          }

          if (bankMatches.length === 0 && structuredOffers.length === 0) {
            for (var k = 0; k < lines.length; k++) {
              var bln = lines[k];
              if (bln.length >= 8 && bln.length <= 120 &&
                  /(?:hdfc|icici|axis|sbi|kotak|indusind|hsbc|amex|idfc|upi|rupay|visa|mastercard|paytm|mobikwik|amazon\s*pay|phonepe|lazypay|simpl|freecharge|cred|navi)/i.test(bln) &&
                  /(?:off|discount|cashback|%)/i.test(bln)) {
                if (bankMatches.indexOf(bln) === -1) bankMatches.push(bln);
                if (bankMatches.length >= 6) break;
              }
            }
          }

          return JSON.stringify({
            loaded: text.trim().length > 150 && !is404,
            hasPayBill: hasPayBill,
            hasBookSeat: hasBookSeat,
            isUnavailable: is404 || tempClosed || (!hasPayBill && !hasBookSeat),
            unavailableReason: is404 ? 'Not available on platform' : (tempClosed ? 'Temporarily closed / unavailable' : ((!hasPayBill && !hasBookSeat) ? 'No Pay Bill or Table Booking active right now' : null)),
            walkinPercent: walkinPct,
            bookingPercent: bookingPct,
            convenienceFee: fee,
            coverCharge: coverCharge,
            feePerGuest: feePerGuest,
            walkinCap: walkinCap,
            bookingCap: bookingCap,
            walkinMinBill: walkinMinBill,
            bookingMinBill: bookingMinBill,
            cashbackPercent: cashbackPct,
            creditsAllowed: creditsAllowed,
            maxRedeemableCredits: maxRedeemableCredits,
            maxCreditPercent: maxCreditPercent,
            bankOfferTexts: bankMatches,
            structuredBankOffers: structuredOffers,
            bookingSlotHints: slotHints,
            primeEligible: primeEligible,
            feeAdjustedAgainstBill: feeAdjustedAgainstBill,
            exactPayableTotal: exactPayableTotal,
            exactDiscountAmount: exactDiscountAmount,
            exactFeeAmount: exactFeeAmount,
            retrievedFromPaymentPage: retrievedFromPaymentPage,
            paymentPageUnavailable: paymentPageUnavailable,
            availableSlots: availableSlots
          });
        } catch (e) {
          return JSON.stringify({ loaded: false });
        }
      })();
    ''';
  }

  /// Watches active WebView flow for payment or booking completion confirmation.
  static String buildTransactionWatchScript() {
    return r'''
      (function() {
        try {
          var text = (document.body && document.body.innerText) ? document.body.innerText : '';
          var url = (location.href || '').toLowerCase();
          var confirmedUrl = /\/confirmation|\/thank-?you|\/receipt|booking-confirmed|payment-success/i.test(url);
          var confirmedText = /(?:payment\s+successful|bill\s+paid\s+successfully|booking\s+confirmed|table\s+reserved|reservation\s+confirmed|you\s+saved\s+₹|order\s+successful|transaction\s+successful)/i.test(text);
          return JSON.stringify({ confirmed: confirmedUrl || confirmedText });
        } catch (e) {
          return JSON.stringify({ confirmed: false });
        }
      })();
    ''';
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

  static WebVenueLiveState? parseVenueInspectionResult(String platformKey, dynamic rawResult) {
    if (rawResult == null) return null;
    try {
      var str = rawResult.toString().trim();
      if (str.startsWith('"') && str.endsWith('"')) {
        str = jsonDecode(str).toString();
      }
      final map = jsonDecode(str) as Map<String, dynamic>;
      return WebVenueLiveState(
        platformKey: normalizeKey(platformKey),
        loaded: map['loaded'] == true,
        hasPayBill: map['hasPayBill'] == true,
        hasBookSeat: map['hasBookSeat'] == true,
        isUnavailable: map['isUnavailable'] == true,
        unavailableReason: map['unavailableReason']?.toString(),
        walkinPercent: (map['walkinPercent'] as num?)?.toDouble(),
        bookingPercent: (map['bookingPercent'] as num?)?.toDouble(),
        convenienceFee: (map['convenienceFee'] as num?)?.toDouble(),
        coverCharge: (map['coverCharge'] as num?)?.toDouble(),
        feePerGuest: map['feePerGuest'] is bool ? map['feePerGuest'] as bool : null,
        walkinCap: (map['walkinCap'] as num?)?.toDouble(),
        bookingCap: (map['bookingCap'] as num?)?.toDouble(),
        walkinMinBill: (map['walkinMinBill'] as num?)?.toDouble(),
        bookingMinBill: (map['bookingMinBill'] as num?)?.toDouble(),
        cashbackPercent: (map['cashbackPercent'] as num?)?.toDouble(),
        creditsAllowed: map['creditsAllowed'] == true,
        maxRedeemableCredits: (map['maxRedeemableCredits'] as num?)?.toDouble(),
        maxCreditPercent: (map['maxCreditPercent'] as num?)?.toDouble(),
        bankOfferTexts: (map['bankOfferTexts'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        structuredBankOffers: (map['structuredBankOffers'] as List?)
                ?.whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList() ??
            const [],
        bookingSlotHints: (map['bookingSlotHints'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        primeEligible: map['primeEligible'] is bool ? map['primeEligible'] as bool : null,
        feeAdjustedAgainstBill:
            map['feeAdjustedAgainstBill'] is bool ? map['feeAdjustedAgainstBill'] as bool : null,
        exactPayableTotal: (map['exactPayableTotal'] as num?)?.toDouble(),
        exactDiscountAmount: (map['exactDiscountAmount'] as num?)?.toDouble(),
        exactFeeAmount: (map['exactFeeAmount'] as num?)?.toDouble(),
        retrievedFromPaymentPage: map['retrievedFromPaymentPage'] == true,
        paymentPageUnavailable: map['paymentPageUnavailable'] == true,
        availableSlots: (map['availableSlots'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      );
    } catch (_) {
      return null;
    }
  }

  static bool parseTransactionConfirmed(dynamic rawResult) {
    if (rawResult == null) return false;
    try {
      var str = rawResult.toString().trim();
      if (str.startsWith('"') && str.endsWith('"')) {
        str = jsonDecode(str).toString();
      }
      final map = jsonDecode(str) as Map<String, dynamic>;
      return map['confirmed'] == true;
    } catch (_) {
      return false;
    }
  }

  /// Applies inspected account state (signed-in status, credits, One/Prime badge) to local storage.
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
      } else if (key == 'magicpin' &&
          snapshot.membership == 'magicPro' &&
          !settings.hasMagicPro) {
        settings.hasMagicPro = true;
        changed = true;
      }
      if (changed) await offerService.saveSettings(settings);
    }
  }

  static Future<int> getConnectedCount() async {
    final accounts = await AccountStorageService.loadAccounts();
    return accounts.values.where((a) => a.isLoggedIn).length;
  }
}
