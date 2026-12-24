import 'dart:math';
import '../models/dine_out_quote.dart';

/// Detailed breakdown for a single dining platform calculation.
class DineOutBreakdown {
  final DineOutQuote quote;
  final double bill;
  final double notEligible;
  final double eligible;
  final double platformDiscount;
  final double afterPlatform;
  final double bankDiscount;
  final bool bankMinBillMet;
  final double creditsApplied;
  final double coverCharge;
  final double payable;
  final double totalSpent;
  final double effectiveCost;
  final double savingsVsBill;

  const DineOutBreakdown({
    required this.quote,
    required this.bill,
    required this.notEligible,
    required this.eligible,
    required this.platformDiscount,
    required this.afterPlatform,
    required this.bankDiscount,
    required this.bankMinBillMet,
    this.creditsApplied = 0.0,
    this.coverCharge = 0.0,
    required this.payable,
    required this.totalSpent,
    required this.effectiveCost,
    required this.savingsVsBill,
  });
}

/// Comparison result across all evaluated dining platforms.
class DineOutComparisonResult {
  final String restaurantName;
  final double totalBill;
  final double notEligibleAmount;
  final List<DineOutBreakdown> rankedBreakdowns; // sorted from lowest effectiveCost to highest
  final DineOutBreakdown? winner; // first in ranked list
  final double maxSavingsVsBill; // winner's savings vs bill
  final bool hasTie;

  const DineOutComparisonResult({
    required this.restaurantName,
    required this.totalBill,
    required this.notEligibleAmount,
    required this.rankedBreakdowns,
    required this.winner,
    required this.maxSavingsVsBill,
    required this.hasTie,
  });
}

/// Pure business logic engine for calculating dine-out savings.
class DineOutCalculator {
  /// Rounds value to 2 decimal places.
  static double round(double val) {
    return (val * 100).roundToDouble() / 100;
  }

  /// Formats Indian Rupee values (e.g. ₹2,450 or ₹2,450.50).
  static String formatRupees(double amount) {
    final clean = round(amount);
    if (clean % 1 == 0) {
      return '₹${clean.toInt()}';
    }
    return '₹${clean.toStringAsFixed(2)}';
  }

  /// Calculates the line-by-line breakdown for a single platform.
  ///
  /// Steps:
  /// 1. eligible = bill − notEligible
  /// 2. platformDiscount = min(eligible × offer%, cap if set)
  /// 3. afterPlatform = bill − platformDiscount
  /// 4. bankDiscount = 0 if afterPlatform < minimum bill, else min(afterPlatform × bank%, cap if set)
  /// 5. payable = afterPlatform − bankDiscount + convenienceFee
  /// 6. totalSpent = payable + (bookingAmount if NOT adjusted, else 0)
  /// 7. effectiveCost = totalSpent − cashbackValue
  static DineOutBreakdown calculateBreakdown({
    required double bill,
    required double notEligible,
    required DineOutQuote quote,
  }) {
    final cleanBill = bill < 0 ? 0.0 : bill;
    final cleanNotEligible = notEligible < 0 ? 0.0 : min(notEligible, cleanBill);

    // 1. eligible = bill − notEligible
    final eligible = max(0.0, cleanBill - cleanNotEligible);

    // 2. platformDiscount = min(eligible × offer%, cap if set) or flat discount
    double rawPlatformDiscount = 0.0;
    if (quote.platformOfferPercent > 0) {
      rawPlatformDiscount = eligible * (quote.platformOfferPercent / 100.0);
    } else if (quote.platformFlatDiscount > 0) {
      rawPlatformDiscount = min(quote.platformFlatDiscount, eligible);
    }
    double platformDiscount = rawPlatformDiscount;
    if (quote.platformOfferCap != null && quote.platformOfferCap! > 0) {
      platformDiscount = min(platformDiscount, quote.platformOfferCap!);
    }
    platformDiscount = round(max(0.0, platformDiscount));

    // 3. afterPlatform = bill − platformDiscount
    final afterPlatform = round(max(0.0, cleanBill - platformDiscount));

    // 4. bankDiscount = 0 if afterPlatform < minimum bill, else min(afterPlatform × bank%, cap if set) or flat discount
    bool bankMinBillMet = true;
    if (quote.bankOfferMinBill != null && quote.bankOfferMinBill! > 0) {
      if (afterPlatform < quote.bankOfferMinBill!) {
        bankMinBillMet = false;
      }
    }

    double bankDiscount = 0.0;
    if (bankMinBillMet) {
      if (quote.bankOfferPercent > 0) {
        double rawBankDiscount = afterPlatform * (quote.bankOfferPercent / 100.0);
        if (quote.bankOfferCap != null && quote.bankOfferCap! > 0) {
          rawBankDiscount = min(rawBankDiscount, quote.bankOfferCap!);
        }
        bankDiscount = round(max(0.0, rawBankDiscount));
      } else if (quote.bankFlatDiscount > 0) {
        bankDiscount = round(max(0.0, min(quote.bankFlatDiscount, afterPlatform)));
      }
    }

    // 5. payable = max(0, afterPlatform − bankDiscount − creditsApplied) + convenienceFee
    final afterBank = max(0.0, afterPlatform - bankDiscount);
    final cleanCredits = round(min(afterBank, max(0.0, quote.creditsApplied)));
    final cleanConvenience = quote.convenienceFee < 0 ? 0.0 : quote.convenienceFee;
    final payable = round(max(0.0, afterBank - cleanCredits + cleanConvenience));
    final cleanCover = round(max(0.0, quote.coverCharge));

    // 6. totalSpent = payable + (bookingAmount if NOT adjusted, else 0)
    final cleanBooking = quote.bookingAmount < 0 ? 0.0 : quote.bookingAmount;
    final extraBookingPaid = quote.isBookingAdjusted ? 0.0 : cleanBooking;
    final totalSpent = round(payable + extraBookingPaid);

    // 7. effectiveCost = totalSpent − cashbackValue
    final cleanCashback = quote.cashbackValue < 0 ? 0.0 : quote.cashbackValue;
    final effectiveCost = round(totalSpent - cleanCashback);

    // Savings vs paying direct restaurant bill
    final savingsVsBill = round(cleanBill - effectiveCost);

    return DineOutBreakdown(
      quote: quote,
      bill: round(cleanBill),
      notEligible: round(cleanNotEligible),
      eligible: round(eligible),
      platformDiscount: platformDiscount,
      afterPlatform: afterPlatform,
      bankDiscount: bankDiscount,
      bankMinBillMet: bankMinBillMet,
      creditsApplied: cleanCredits,
      coverCharge: cleanCover,
      payable: payable,
      totalSpent: totalSpent,
      effectiveCost: effectiveCost,
      savingsVsBill: savingsVsBill,
    );
  }

  /// Evaluates multiple dining platform quotes and ranks them by effectiveCost.
  static DineOutComparisonResult evaluate({
    required String restaurantName,
    required double totalBill,
    required double notEligibleAmount,
    required List<DineOutQuote> quotes,
  }) {
    final breakdowns = quotes.map((q) {
      return calculateBreakdown(
        bill: totalBill,
        notEligible: notEligibleAmount,
        quote: q,
      );
    }).toList();

    // Sort by effectiveCost ascending (lowest cost is winner)
    breakdowns.sort((a, b) => a.effectiveCost.compareTo(b.effectiveCost));

    DineOutBreakdown? winner = breakdowns.isNotEmpty ? breakdowns.first : null;
    double maxSavings = winner != null ? winner.savingsVsBill : 0.0;

    bool hasTie = false;
    if (breakdowns.length >= 2) {
      hasTie = (breakdowns[0].effectiveCost - breakdowns[1].effectiveCost).abs() < 0.01;
    }

    return DineOutComparisonResult(
      restaurantName: restaurantName.trim().isEmpty ? 'Restaurant' : restaurantName.trim(),
      totalBill: round(totalBill),
      notEligibleAmount: round(notEligibleAmount),
      rankedBreakdowns: breakdowns,
      winner: winner,
      maxSavingsVsBill: maxSavings,
      hasTie: hasTie,
    );
  }
}
