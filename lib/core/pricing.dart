import 'dart:math' as math;
import 'models.dart';
import 'state.dart';

class Quote {
  final Site site;
  final Mode mode;
  final double bill;
  final double notEligible;
  final double eligibleBill;
  final int splitCount;
  final Offer offer;
  final double flatDisc;
  final BankOffer? bank;
  final double bankDisc;
  final BankOffer? cashbackOffer;
  final double cashbackLater;
  final double earnLater;
  final double credit;
  final double fee;
  final double payNow;
  final bool isEstimated;

  const Quote({
    required this.site,
    required this.mode,
    required this.bill,
    this.notEligible = 0.0,
    double? eligibleBill,
    this.splitCount = 1,
    required this.offer,
    required this.flatDisc,
    this.bank,
    this.bankDisc = 0,
    this.cashbackOffer,
    this.cashbackLater = 0,
    this.earnLater = 0,
    required this.credit,
    required this.fee,
    required this.payNow,
    this.isEstimated = false,
  }) : eligibleBill = eligibleBill ?? (bill > notEligible ? bill - notEligible : 0.0);

  double get perPersonPay => splitCount > 1 ? payNow / splitCount : payNow;
  double get effectiveCost => payNow - cashbackLater - earnLater;
  double get effectivePerPerson => splitCount > 1 ? effectiveCost / splitCount : effectiveCost;
}

class QuoteResult {
  final Quote? quote;
  final String why; // shown when quote is null
  const QuoteResult(this.quote, this.why);
}

double _disc(double percent, double flat, double? cap, double base) {
  if (base <= 0) return 0;
  var d = percent > 0 ? base * percent / 100 : flat;
  if (cap != null && cap > 0 && d > cap) d = cap;
  return d > base ? base : d;
}

/// net = bill − restaurant offer − card offer − credits + booking fee
/// Restaurant offer applies only to `eligible = bill - clampedNotEligible`.
QuoteResult quoteFor({
  required PageOffers page,
  required Mode mode,
  required double bill,
  double notEligible = 0.0,
  int splitCount = 1,
  required Settings settings,
  required Wallet wallet,
  DateTime? now,
  bool isEstimated = false,
}) {
  final t = now ?? DateTime.now();
  final safeNotEligible = notEligible.clamp(0.0, bill > 0 ? bill : 0.0).toDouble();
  final eligible = math.max(0.0, bill - safeNotEligible);
  final safeSplit = math.max(1, splitCount);

  Offer? best;
  var bestNet = double.infinity;
  final skipped = <String>[];

  for (final o in page.offers) {
    if (o.mode != mode) continue;
    if (!o.days.contains(t.weekday)) { skipped.add('${o.title}: not valid today'); continue; }
    if (o.needsOne && !settings.hasSwiggyOne) { skipped.add('${o.title}: needs Swiggy One'); continue; }
    if (eligible < o.minBill) { skipped.add('${o.title}: min eligible bill ₹${o.minBill.round()}'); continue; }
    final fee = o.fee > 0 ? o.fee : settings.convenienceFee(page.site, mode);
    final net = bill - _disc(o.percent, o.flat, o.cap, eligible) + fee;
    if (net < bestNet) { best = o; bestNet = net; }
  }
  if (best == null) {
    return QuoteResult(null, skipped.isEmpty ? 'No ${mode.name} offer listed' : skipped.join('; '));
  }

  // EazyDiner Prime guarantee: min 25% OFF
  var effectiveOffer = best;
  if (page.site == Site.eazydiner && settings.hasEazyDinerPrime) {
    if (effectiveOffer.percent < 25.0) {
      effectiveOffer = Offer(
        site: Site.eazydiner,
        mode: mode,
        title: '👑 Prime Guaranteed 25% OFF',
        percent: 25.0,
        cap: effectiveOffer.cap != null && effectiveOffer.cap! > 0 ? math.max(effectiveOffer.cap!, 1000.0) : 1000.0,
        fee: effectiveOffer.fee,
        minBill: effectiveOffer.minBill,
      );
    }
  }

  final flatDisc = _disc(effectiveOffer.percent, effectiveOffer.flat, effectiveOffer.cap, eligible);
  final payable = math.max(0.0, bill - flatDisc); // card offers apply after the restaurant offer

  BankOffer? bank, cb;
  var bankDisc = 0.0, cbAmt = 0.0;
  for (final b in page.bank) {
    if (b.newUserOnly || !settings.matchesCard(b.matchText)) continue;
    if (payable < b.minBill) continue;
    if (b.maxBill != null && payable > b.maxBill!) continue;
    final d = _disc(b.percent, b.flat, b.cap, payable);
    if (b.cashback) {
      if (d > cbAmt) { cb = b; cbAmt = d; }
    } else if (d > bankDisc) {
      bank = b; bankDisc = d;
    }
  }

  final afterBank = math.max(0.0, payable - bankDisc);
  final credit = math.min(
      wallet.available(page.site, t), afterBank * settings.redeem(page.site) / 100);
  final effectiveFee = effectiveOffer.fee > 0 ? effectiveOffer.fee : settings.convenienceFee(page.site, mode);
  final payNow = afterBank - credit + effectiveFee;
  var earn = mode == Mode.walkin ? afterBank * page.earnPercent / 100 : 0.0;
  if (page.site == Site.eazydiner && settings.hasEazyDinerPrime) {
    earn = earn * 2; // 2X EazyPoints for Prime members
  }

  return QuoteResult(
    Quote(
      site: page.site,
      mode: mode,
      bill: bill,
      notEligible: safeNotEligible,
      eligibleBill: eligible,
      splitCount: safeSplit,
      offer: effectiveOffer,
      flatDisc: flatDisc,
      bank: bank,
      bankDisc: bankDisc,
      cashbackOffer: cb,
      cashbackLater: cbAmt,
      earnLater: earn,
      credit: credit,
      fee: effectiveFee,
      payNow: payNow,
      isEstimated: isEstimated,
    ),
    '',
  );
}
