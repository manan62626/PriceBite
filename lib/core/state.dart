import 'dart:math' as math;
import 'models.dart';

class Settings {
  bool hasSwiggyOne;
  bool hasEazyDinerPrime;
  List<String> cards; // keywords, e.g. "indusind platinum", "infinia", "upi"
  Map<Site, double> redeemPct; // max % of bill that credits may cover
  Map<Site, double>? customFees; // platform convenience fees

  Settings({
    this.hasSwiggyOne = false,
    this.hasEazyDinerPrime = false,
    List<String>? cards,
    Map<Site, double>? redeemPct,
    this.customFees,
  })  : cards = cards ?? ['all'],
        redeemPct = redeemPct ?? {};

  double redeem(Site s) => redeemPct[s] ?? 100;

  double convenienceFee(Site s, Mode m) {
    if (customFees != null && customFees!.containsKey(s)) {
      return customFees![s]!;
    }
    return switch (s) {
      Site.district => 29.0,
      Site.swiggy => 25.0, // 21.18 fee + 3.82 GST
      Site.eazydiner => 15.0,
      Site.magicpin => 5.0,
    };
  }

  bool matchesCard(String text) {
    if (cards.isEmpty) return false;
    if (cards.contains('all') || cards.contains('any')) return true;
    final lower = text.toLowerCase();
    return cards.any((k) {
      final t = k.trim().toLowerCase();
      return t.isNotEmpty && lower.contains(t);
    });
  }

  Map<String, dynamic> toJson() => {
        'one': hasSwiggyOne,
        'prime': hasEazyDinerPrime,
        'cards': cards,
        'redeem': {for (final e in redeemPct.entries) e.key.name: e.value},
        if (customFees != null)
          'fees': {for (final e in customFees!.entries) e.key.name: e.value},
      };

  static Settings fromJson(Map j) => Settings(
        hasSwiggyOne: j['one'] == true,
        hasEazyDinerPrime: j['prime'] == true,
        cards: ((j['cards'] as List?) ?? const []).cast<String>(),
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
