import 'dart:math' as math;
import 'models.dart';

enum PaymentMethodMode { cards, upi, wallet }

extension PaymentMethodModeInfo on PaymentMethodMode {
  String get label => switch (this) {
        PaymentMethodMode.cards => 'My Cards',
        PaymentMethodMode.upi => 'UPI',
        PaymentMethodMode.wallet => 'Wallet',
      };
}

class Settings {
  bool hasSwiggyOne;
  bool hasEazyDinerPrime;
  bool hasMagicPro;
  List<String> cards; // keywords, e.g. "indusind platinum", "infinia"
  List<String> wallets; // keywords, e.g. "paytm", "mobikwik", "amazon pay"
  PaymentMethodMode paymentMode;
  Map<Site, double> redeemPct; // max % of bill that credits may cover
  Map<Site, double>? customFees; // platform convenience fees

  Settings({
    this.hasSwiggyOne = false,
    this.hasEazyDinerPrime = false,
    this.hasMagicPro = false,
    List<String>? cards,
    List<String>? wallets,
    this.paymentMode = PaymentMethodMode.cards,
    Map<Site, double>? redeemPct,
    this.customFees,
  })  : cards = cards ?? ['all'],
        wallets = wallets ?? <String>[],
        redeemPct = redeemPct ?? {};

  double redeem(Site s) => redeemPct[s] ?? 100;

  static double defaultWalkinFee(Site s) => switch (s) {
        Site.district => 29.0,
        Site.swiggy => 25.0, // 21.18 fee + 3.82 GST
        Site.eazydiner => 20.0, // Live PayEazy checkout convenience fee
        Site.magicpin => 5.0,
      };

  double convenienceFee(Site s, Mode m) {
    if (m == Mode.booking) {
      return 0.0; // Table reservation itself has ₹0 convenience fee across all 4 platforms
    }
    if (customFees != null && customFees!.containsKey(s)) {
      return customFees![s]!;
    }
    return defaultWalkinFee(s);
  }

  static bool _matchesKeywordList(List<String> keywords, String text) {
    if (keywords.isEmpty) return false;
    final lower = text.toLowerCase();
    final compactLower = lower.replaceAll(' ', '');
    for (final raw in keywords) {
      final t = raw.trim().toLowerCase();
      if (t.isEmpty) continue;
      if (lower.contains(t) || compactLower.contains(t.replaceAll(' ', ''))) {
        return true;
      }
      // Match first significant bank/wallet token (e.g. "HDFC Regalia Gold" -> "hdfc",
      // "Amazon Pay" -> "amazonpay", "MobiKwik" -> "mbk"/"mobikwik")
      final words = t.split(RegExp(r'[^a-z0-9]+')).where((w) => w.length >= 3).toList();
      if (words.isNotEmpty) {
        final primary = words.first;
        if (primary == 'mobikwik' && (lower.contains('mbk') || lower.contains('mobikwik'))) {
          return true;
        }
        if (primary != 'bank' &&
            primary != 'card' &&
            primary != 'credit' &&
            primary != 'debit' &&
            primary != 'upi' &&
            primary != 'pay' &&
            RegExp(r'\b' + RegExp.escape(primary) + r'\b').hasMatch(lower)) {
          return true;
        }
      }
    }
    return false;
  }

  bool matchesCard(String text) {
    if (cards.isEmpty) return false;
    if (cards.contains('all') || cards.contains('any')) return true;
    return _matchesKeywordList(cards, text);
  }

  bool matchesPaymentOffer(BankOffer offer) {
    if (cards.contains('all') || cards.contains('any')) return true;
    switch (paymentMode) {
      case PaymentMethodMode.upi:
        return offer.kind == PaymentKind.upi;
      case PaymentMethodMode.wallet:
        if (offer.kind != PaymentKind.wallet) return false;
        return _matchesKeywordList(wallets, offer.matchText);
      case PaymentMethodMode.cards:
        if (offer.kind != PaymentKind.card) return false;
        return matchesCard(offer.matchText);
    }
  }

  Map<String, dynamic> toJson() => {
        'one': hasSwiggyOne,
        'prime': hasEazyDinerPrime,
        'magicPro': hasMagicPro,
        'cards': cards,
        'wallets': wallets,
        'paymentMode': paymentMode.name,
        'redeem': {for (final e in redeemPct.entries) e.key.name: e.value},
        if (customFees != null)
          'fees': {for (final e in customFees!.entries) e.key.name: e.value},
      };

  static Settings fromJson(Map j) {
    final rawCards = ((j['cards'] as List?) ?? const [])
        .cast<String>()
        .where((c) => c.toLowerCase() != 'upi')
        .toList();
    final rawMode = j['paymentMode']?.toString();
    final PaymentMethodMode resolvedMode =
        (rawMode != null && PaymentMethodMode.values.any((m) => m.name == rawMode))
            ? PaymentMethodMode.values.byName(rawMode)
            : (rawCards.isNotEmpty ? PaymentMethodMode.cards : PaymentMethodMode.upi);
    return Settings(
      hasSwiggyOne: j['one'] == true,
      hasEazyDinerPrime: j['prime'] == true,
      hasMagicPro: j['magicPro'] == true,
      cards: rawCards,
      wallets: ((j['wallets'] as List?) ?? const []).cast<String>(),
      paymentMode: resolvedMode,
      redeemPct: {
        for (final e in ((j['redeem'] as Map?) ?? const {}).entries)
          Site.values.byName(e.key as String): (e.value as num).toDouble()
      },
      customFees: j['fees'] is Map
          ? {
              for (final e in (j['fees'] as Map).entries)
                Site.values.byName(e.key as String): (e.value as num).toDouble()
            }
          : null,
    );
  }
}

class CreditLot {
  final String id;
  final Site site;
  double amount;
  final DateTime? expiry;
  final String note;
  CreditLot({required this.id, required this.site, required this.amount, this.expiry, this.note = ''});

  Map<String, dynamic> toJson() => {
        'id': id, 'site': site.name, 'amount': amount,
        'expiry': expiry?.toIso8601String(), 'note': note,
      };

  static CreditLot fromJson(Map j) => CreditLot(
        id: j['id'] as String,
        site: Site.values.byName(j['site'] as String),
        amount: (j['amount'] as num).toDouble(),
        expiry: j['expiry'] == null ? null : DateTime.parse(j['expiry'] as String),
        note: (j['note'] as String?) ?? '',
      );
}

class Wallet {
  final List<CreditLot> lots;
  Wallet([List<CreditLot>? lots]) : lots = lots ?? [];

  bool _live(CreditLot l, DateTime now) =>
      l.amount > 0 && (l.expiry == null || l.expiry!.isAfter(now));

  double available(Site s, DateTime now) =>
      lots.where((l) => l.site == s && _live(l, now)).fold(0.0, (a, l) => a + l.amount);

  /// Uses the soonest-expiring credit first.
  void spend(Site s, double amount, DateTime now) {
    final live = lots.where((l) => l.site == s && _live(l, now)).toList()
      ..sort((a, b) => (a.expiry ?? DateTime(9999)).compareTo(b.expiry ?? DateTime(9999)));
    var left = amount;
    for (final l in live) {
      if (left <= 0) break;
      final take = math.min(l.amount, left);
      l.amount -= take;
      left -= take;
    }
    lots.removeWhere((l) => l.amount <= 0.009);
  }
}
