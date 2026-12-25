import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'account_storage_service.dart';
import 'offer_service.dart';
import 'platform_js_scripts.dart';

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
  }) =>
      PlatformJsScripts.buildBillPrefillScript(
        normalizeKey(platformKey),
        billAmount,
        allowAutoClick: allowAutoClick,
      );


  static const Map<String, List<String>> _platformAllowedHosts = {
    'district': ['district.in', 'edition.in', 'zomato.com'],
    'swiggy': ['swiggy.com'],
    'eazydiner': ['eazydiner.com'],
    'magicpin': ['magicpin.in'],
  };

  static const List<String> _sharedCheckoutAndAuthHosts = [
    'razorpay.com',
    'payu.in',
    'payu.money',
    'payubiz.in',
    'juspay.in',
    'billdesk.com',
    'paytm.in',
    'paytm.com',
    'phonepe.com',
    'cashfree.com',
    'ccavenue.com',
    'npci.org.in',
    'hdfcbank.com',
    'icicibank.com',
    'axisbank.com',
    'sbi.co.in',
    'onlinesbi.sbi',
    'kotak.com',
    'indusind.com',
    'idfcfirstbank.com',
    'yesbank.in',
    'accounts.google.com',
    'appleid.apple.com',
    'pay.google.com',
  ];

  static bool _hostMatchesSuffix(String host, String allowed) =>
      host == allowed || host.endsWith('.$allowed');

  /// Returns the owned root domains for [platformKey] (used for allowlisting and cookie clearing).
  static List<String> allowedHostsFor(String platformKey) =>
      List.unmodifiable(_platformAllowedHosts[normalizeKey(platformKey)] ?? const []);

  static const MethodChannel _sessionChannel = MethodChannel('com.pricebite/share_receiver');

  /// Restricts logged-in platform WebViews strictly to the platform's own domains
  /// plus trusted Indian payment/3DS/auth hosts (sending everything else to the system browser).
  static bool isAllowedPlatformHost(String platformKey, Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return true;
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    final key = normalizeKey(platformKey);
    final platformHosts = _platformAllowedHosts[key] ?? const [];
    if (platformHosts.any((h) => _hostMatchesSuffix(host, h))) return true;
    return _sharedCheckoutAndAuthHosts.any((h) => _hostMatchesSuffix(host, h));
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
    } else if (key == 'magicpin' && settings.hasMagicPro) {
      settings.hasMagicPro = false;
      changed = true;
    }
    if (changed) {
      await offerService.saveSettings(settings);
    }

    final hasOtherConnected = accounts.values.any((a) => a.isLoggedIn);
    try {
      await _sessionChannel.invokeMethod('clearDomainCookies', {
        'domains': allowedHostsFor(key),
        'clearAllIfEmpty': !hasOtherConnected,
      });
    } catch (_) {}
  }

  static const String domainStorageResetJs = PlatformJsScripts.domainStorageResetJs;

  /// Hides intrusive sticky "Open in App" banners inside mobile webviews cleanly.
  static const String hideAppUpsellBannerJs = PlatformJsScripts.hideAppUpsellBannerJs;

  /// Privacy-safe JS inspection script extracting ONLY signed-in status, balance, and membership.
  static String buildInspectionScript(String platformKey) =>
      PlatformJsScripts.buildInspectionScript(normalizeKey(platformKey));

  /// Navigates into a platform's live Pre-book date, guests & meal-slot view (e.g. District `/book`).
  static String buildBookingNavigateScript(
    String platformKey, {
    required String targetDateIso,
    required int guests,
    required String targetSlot,
  }) =>
      PlatformJsScripts.buildBookingNavigateScript(
        normalizeKey(platformKey),
        targetDateIso: targetDateIso,
        guests: guests,
        targetSlot: targetSlot,
      );

  /// Watches rendered venue/payment page in background WebView to verify live Pay Bill vs Book Seats.
  static String buildVenueInspectionScript(
    String platformKey, {
    bool isBooking = false,
    bool hasSwiggyOne = false,
    double billAmount = 0,
    String? targetDateIso,
    int guests = 2,
    String targetSlot = 'all',
  }) =>
      PlatformJsScripts.buildVenueInspectionScript(
        normalizeKey(platformKey),
        isBooking: isBooking,
        hasSwiggyOne: hasSwiggyOne,
        billAmount: billAmount,
        targetDateIso: targetDateIso,
        guests: guests,
        targetSlot: targetSlot,
      );

  /// Watches active WebView flow for payment or booking completion confirmation.
  static String buildTransactionWatchScript() =>
      PlatformJsScripts.buildTransactionWatchScript();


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
